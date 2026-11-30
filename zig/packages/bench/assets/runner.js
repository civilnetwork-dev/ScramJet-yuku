// sj-bench's in-page runner. The Zig driver opens /__bench/host?... in a fresh
// browser profile; this page sets the contender up, runs one scenario, and
// posts every measurement back to the server, which writes them out.
(async () => {
	const P = new URLSearchParams(location.search);
	const run = P.get("run");
	const scenario = P.get("scenario");
	const contender = P.get("contender");
	const repeats = Number(P.get("repeats") || 3);
	const target = P.get("target"); // primary origin fixtures and tests are served from
	const targetB = P.get("target_b") || target; // cross-origin target for frames & fidelity
	const wisp = P.get("wisp");
	const concurrency = Number(P.get("concurrency") || (scenario === "wpt" ? 8 : 4));
	const framesEl = document.getElementById("frames");

	const post = (path, data) =>
		fetch(path, { method: "POST", body: JSON.stringify({ run, ...data }) });
	const result = (data) => post("/__bench/result", { scenario, contender, ...data });
	const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
	const median = (xs) => {
		const s = [...xs].sort((a, b) => a - b);
		return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2;
	};

	function newIframe() {
		const iframe = document.createElement("iframe");
		framesEl.append(iframe);
		return iframe;
	}

	/** resolves on the iframe's next load event, or rejects after `timeout` */
	function nextLoad(iframe, timeout = 30000) {
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => reject(new Error("load timed out")), timeout);
			iframe.addEventListener(
				"load",
				() => {
					clearTimeout(timer);
					resolve();
				},
				{ once: true }
			);
		});
	}

	/** polls an iframe's documentElement[data-bench-result] until JSON appears */
	async function waitBenchResult(loader, timeoutMs = 60000) {
		const deadline = performance.now() + timeoutMs;
		while (performance.now() < deadline) {
			try {
				const raw = loader.doc()?.documentElement?.getAttribute("data-bench-result");
				if (raw) return JSON.parse(raw);
			} catch {
				// cross-origin / still navigating
			}
			await sleep(25);
		}
		throw new Error("data-bench-result timed out");
	}

	async function createEpoxyTransport() {
		try {
			const mod = await import("/epoxy/index.mjs");
			const Ctor = mod.default || mod.EpoxyTransport || mod.EpoxyClient;
			if (Ctor) return new Ctor({ wisp });
		} catch {
			// fall back to classic script global
		}
		if (window.EpoxyTransport) {
			const Ctor =
				window.EpoxyTransport.default ||
				window.EpoxyTransport.EpoxyClient ||
				window.EpoxyTransport;
			return new Ctor({ wisp });
		}
		if (window.LibcurlTransport) {
			const Ctor =
				window.LibcurlTransport.default ||
				window.LibcurlTransport.LibcurlClient ||
				window.LibcurlTransport;
			return new Ctor({ wisp });
		}
		throw new Error("no proxy transport available");
	}

	async function registerScramjetSW() {
		const registration = await navigator.serviceWorker.register("/sw.js");
		await navigator.serviceWorker.ready;
		if (!navigator.serviceWorker.controller) {
			await new Promise((resolve) =>
				navigator.serviceWorker.addEventListener("controllerchange", resolve, {
					once: true,
				})
			);
		}
		return navigator.serviceWorker.controller ?? registration.active;
	}

	// a contender is `n` loaders: go(url) navigates and resolves with the ms
	// from the navigation to the load event, doc() is the loaded document
	const contenders = {
		async native(n) {
			return Array.from({ length: n }, () => {
				const iframe = newIframe();
				return {
					async go(url, timeout) {
						const loaded = nextLoad(iframe, timeout);
						const t0 = performance.now();
						iframe.src = url;
						await loaded;
						return performance.now() - t0;
					},
					doc: () => {
						try {
							return iframe.contentDocument;
						} catch {
							return null;
						}
					},
					iframe,
				};
			});
		},

		async scramjet(n) {
			// Kick off SW registration and transport creation concurrently with WASM compile
			const swPromise = registerScramjetSW();
			const transport = await createEpoxyTransport();
			const controller = new $scramjetController.Controller({
				serviceworker: swPromise,
				transport,
				config: {
					scramjetPath: "/scramjet/scramjet.js",
					injectPath: "/scramjet/controller.inject.js",
					wasmPath: "/scramjet/scramjet.wasm",
					rewriteWorkerPath: "/scramjet/rewrite.worker.js",
				},
			});
			await controller.wait();
			window.__controller = controller;

			return Array.from({ length: n }, () => {
				const iframe = newIframe();
				const frame = controller.createFrame(iframe);
				return {
					async go(url, timeout) {
						const loaded = nextLoad(iframe, timeout);
						const t0 = performance.now();
						frame.go(url);
						await loaded;
						return performance.now() - t0;
					},
					doc: () => iframe.contentDocument,
					iframe,
				};
			});
		},

		async stomp(n) {
			const StompMod = await import("/stomp/controller.mjs").catch(() => null);
			const StompCtor = StompMod?.default || StompMod?.StompController || window.StompController;
			if (!StompCtor) throw new Error("StompController not found");
			const controller = new StompCtor({
				serviceworker: StompCtor.register("/stomp/"),
				transport: { module: "/epoxy/index.mjs", options: [{ wisp }] },
				directory: "/stomp/",
				codec: "xor",
				cache: true,
				serviceWorkers: true,
				adblock: false,
			});
			await controller.wait();
			window.__controller = controller;

			return Array.from({ length: n }, () => {
				const iframe = newIframe();
				const frame = controller.createFrame(iframe);
				return {
					async go(url, timeout) {
						const loaded = nextLoad(iframe, timeout);
						const t0 = performance.now();
						frame.go(url);
						await loaded;
						return performance.now() - t0;
					},
					doc: () => iframe.contentDocument,
					iframe,
				};
			});
		},
	};

	// a load counts only when the frame holds the fixture: a load event from
	// any other document (a proxy's error page, an interstitial) is no time
	const fixtureTitles = { article: "An article", many: "200 subresources", corpus: "script corpus" };
	function expectFixture(loader, fixture) {
		const doc = loader.doc();
		if (doc?.title !== fixtureTitles[fixture])
			throw new Error(
				`${fixture}: the load event came from "${doc?.title}" (${doc?.URL}), not the fixture: ` +
					(doc?.body?.innerText ?? "").replace(/\s+/g, " ").slice(0, 400)
			);
	}

	const scenarios = {
		async fixtures() {
			const [loader] = await contenders[contender](1);
			for (const fixture of ["article", "many", "corpus"]) {
				// cold load (warms connection + proxy runtime; HTML is no-cache)
				await loader.go(`${target}/fixtures/${fixture}.html?warm`, 120000);
				expectFixture(loader, fixture);
				for (let i = 0; i < repeats; i++) {
					const ms = await loader.go(`${target}/fixtures/${fixture}.html?r=${i}`, 120000);
					expectFixture(loader, fixture);
					await result({ fixture, ms });
				}
			}
		},

		// one per fresh browser profile: page start to the first fixture's load,
		// the proxy's full setup (SW + WASM + transport) included
		async "first-visit"() {
			const [loader] = await contenders[contender](1);
			await loader.go(`${target}/fixtures/article.html?first`);
			expectFixture(loader, "article");
			await result({ fixture: "article", ms: performance.now() });
		},

		async spa() {
			const [loader] = await contenders[contender](1);
			for (let i = 0; i < repeats; i++) {
				await loader.go(`${target}/fixtures/spa.html?r=${i}`);
				let title = "";
				for (let t = 0; t < 600 && !title.startsWith("done:"); t++) {
					await sleep(25);
					title = loader.doc()?.title ?? "";
				}
				if (!title.startsWith("done:")) throw new Error("the SPA never finished");
				await result({ fixture: "spa", ms: Number(title.slice(5)) });
			}
		},

		// STomp-adapted 20 cross-origin iframes memory & frame-overhead benchmark
		async memory() {
			const [loader] = await contenders[contender](1);
			await loader.go(`${target}/fixtures/blank.html`);
			await sleep(150);
			const baseHeap = performance.memory?.usedJSHeapSize ?? 0;
			const t0 = performance.now();
			await loader.go(
				`${target}/fixtures/frames.html?n=20&other=${encodeURIComponent(targetB)}`,
				60000
			);
			const res = await waitBenchResult(loader, 60000);
			const ms = performance.now() - t0;
			await sleep(250);
			const peakHeap = performance.memory?.usedJSHeapSize ?? 0;
			const deltaMb = Math.max(0, peakHeap - baseHeap) / (1024 * 1024);
			await result({
				fixture: "20-frames",
				ms,
				bytes: Math.max(0, peakHeap - baseHeap),
				mbps: deltaMb,
				probe: { elements: res.loaded, media: res.ready },
			});
		},

		// End-to-end in-browser rewrite throughput on the 14.9 MB script corpus
		// (works identically for native, scramjet, and stomp!)
		async rewrite() {
			const [loader] = await contenders[contender](1);
			const perScript = new Map();
			for (let r = 0; r < repeats; r++) {
				await loader.go(`${target}/fixtures/rewrite.html?r=${r}`, 180000);
				const data = await waitBenchResult(loader, 180000);
				if (data.error) throw new Error(data.error);
				for (const s of data.scripts || []) {
					if (s.ms == null || s.ms <= 0) continue;
					if (!perScript.has(s.id)) perScript.set(s.id, { bytes: s.bytes, times: [] });
					perScript.get(s.id).times.push(s.ms);
				}
			}
			let totalBytes = 0;
			let totalMs = 0;
			for (const [id, info] of perScript.entries()) {
				const ms = median(info.times);
				totalBytes += info.bytes;
				totalMs += ms;
				await result({ fixture: id, ms, bytes: info.bytes, mbps: info.bytes / 1e3 / ms });
			}
			if (totalMs > 0) {
				await result({
					fixture: "all",
					ms: totalMs,
					bytes: totalBytes,
					mbps: totalBytes / 1e3 / totalMs,
				});
			}
		},

		// Built-in STomp-adapted fidelity + escape-leak battery
		async fidelity() {
			const [loader] = await contenders[contender](1);
			await loader.go(`${target}/fidelity/core.html?run=${encodeURIComponent(run)}`, 30000);
			const core = await waitBenchResult(loader, 30000);
			const checks = core.checks || {};
			let passed = 0;
			let total = 0;
			const failed = [];
			for (const [id, ok] of Object.entries(checks)) {
				total++;
				if (ok === true) passed++;
				else failed.push(`${id}=${JSON.stringify(ok)}`);
			}
			await result({
				fixture: "core",
				ms: passed,
				bytes: total,
				error: failed.length ? failed.join("; ") : null,
			});

			await loader.go(`${target}/fidelity/leaks.html?run=${encodeURIComponent(run)}`, 30000);
			await waitBenchResult(loader, 30000);
			await sleep(400);
			const leaks = await (
				await fetch(`/__bench/leaks?run=${encodeURIComponent(run)}`)
			).json();
			await result({
				fixture: "leaks",
				ms: contender === "native" ? 0 : leaks.length,
				bytes: leaks.length,
				error:
					contender !== "native" && leaks.length > 0
						? leaks
								.slice(0, 10)
								.map((h) => `${h.method} ${h.url}`)
								.join("; ")
						: null,
			});
		},

		// every listed test natively or through the proxy, `concurrency` at
		// once; a single non-blocking poller checks /__bench/wpt-done so we never
		// saturate Chrome's 6-connection HTTP/1.1 per-origin limit
		async wpt() {
			const tests = await (await fetch("/__bench/wpt-list")).json();
			const loaders = await contenders[contender](Math.min(concurrency, Math.max(1, tests.length)));
			const waiters = new Map();
			let finishedAll = false;
			const poller = (async () => {
				while (!finishedAll) {
					if (waiters.size > 0) {
						try {
							const doneIds = await (await fetch("/__bench/wpt-done")).json();
							for (const id of doneIds) {
								const resolve = waiters.get(id);
								if (resolve) {
									waiters.delete(id);
									resolve();
								}
							}
						} catch {}
					}
					await sleep(30);
				}
			})();
			const waitDone = (id, timeoutMs = 30000) =>
				new Promise((resolve) => {
					const timer = setTimeout(() => {
						waiters.delete(id);
						resolve();
					}, timeoutMs);
					waiters.set(id, () => {
						clearTimeout(timer);
						resolve();
					});
				});

			let next = 0;
			try {
				await Promise.all(
					loaders.map(async (loader) => {
						while (next < tests.length) {
							const index = next++;
							const id = `${contender}:${index}`;
							const sep = tests[index].includes("?") ? "&" : "?";
							const done = waitDone(id, 30000);
							loader
								.go(`${target}/${tests[index]}${sep}__wpt=${encodeURIComponent(id)}`, 60000)
								.catch(() => {});
							await done;
						}
					})
				);
			} finally {
				finishedAll = true;
				await poller;
			}
		},

		// whether each site comes up through the proxy with content in it
		async sites() {
			const sites = await (await fetch("/__bench/sites")).json();
			const loaders = await contenders[contender](concurrency);
			let next = 0;
			await Promise.all(
				loaders.map(async (loader) => {
					while (next < sites.length) {
						const site = sites[next++];
						let ms = null;
						let error = null;
						try {
							ms = await loader.go(site.url, 30000);
						} catch (e) {
							error = String(e.message || e);
						}
						await sleep(1500);
						const probe = (() => {
							try {
								const d = loader.doc();
								if (!d?.body) return null;
								return {
									title: d.title.slice(0, 120),
									text: d.body.innerText.length,
									elements: d.getElementsByTagName("*").length,
									media:
										d.getElementsByTagName("canvas").length +
										d.getElementsByTagName("video").length,
								};
							} catch (e) {
								return { error: String(e) };
							}
						})();
						await result({
							fixture: site.id,
							category: site.category,
							url: site.url,
							ms,
							error,
							probe,
						});
					}
				})
			);
		},
	};

	try {
		if (!scenarios[scenario]) throw new Error(`no scenario ${scenario}`);
		if (!contenders[contender]) throw new Error(`no contender ${contender}`);
		await scenarios[scenario]();
	} catch (e) {
		await post("/__bench/error", { scenario, contender, message: String(e?.stack || e) });
	} finally {
		await post("/__bench/done", {});
	}
})();
