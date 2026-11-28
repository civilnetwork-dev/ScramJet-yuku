/**
 * Off-main-thread Zig/WASM rewrite worker pool.
 *
 * Lazily spawns dedicated workers once a script/stylesheet crosses the size
 * threshold (24 KiB) so small page loads pay zero worker startup overhead,
 * while large bundles (e.g. `corpus.html`, YouTube, Discord, Photopea) rewrite
 * in parallel across CPU cores with zero-copy `ArrayBuffer` transfers and a
 * single shared `WebAssembly.Module`.
 */

import {
	flagEnabled,
	incumbencyMode,
	type ScramjetContext,
	type URLMeta,
} from "@/index";

const OFFLOAD_MIN_BYTES = 64 * 1024;
const HEX = "0123456789abcdef";

function randomHex(bytes: number): string {
	const buf = crypto.getRandomValues(new Uint8Array(bytes));
	let out = "";
	for (let i = 0; i < bytes; i++) {
		out += HEX[buf[i] >> 4] + HEX[buf[i] & 0xf];
	}
	return out;
}

type PendingJob = {
	bytes: number;
	resolve: (value: any) => void;
	reject: (err: Error) => void;
};

type WorkerSlot = {
	worker: Worker;
	queuedBytes: number;
	pending: Map<number, PendingJob>;
};

export type SupportedCodecKind = "encodeURIComponent" | "xor";

export function detectWorkerCodec(
	encode: (input: string) => string
): SupportedCodecKind | null {
	try {
		const sample = "https://example.com/a?b=1&c=2";
		const out = encode(sample);
		if (out === encodeURIComponent(sample)) return "encodeURIComponent";
		let xor = "";
		for (let i = 0; i < sample.length; i++) {
			xor +=
				(i & 1) === 1
					? String.fromCharCode(sample.charCodeAt(i) ^ 2)
					: sample[i];
		}
		if (out === encodeURIComponent(xor)) return "xor";
	} catch {
		// fall back to inline rewrite
	}
	return null;
}

export class RewriteWorkerPool {
	private slots: WorkerSlot[] = [];
	private nextId = 1;
	private failed = false;
	private initialized = false;
	private readonly maxWorkers: number;

	constructor(
		private readonly workerUrl: string,
		private readonly getModule: () => WebAssembly.Module | null
	) {
		const cores =
			typeof navigator !== "undefined" && navigator.hardwareConcurrency
				? navigator.hardwareConcurrency
				: 4;
		this.maxWorkers = Math.min(4, Math.max(2, Math.floor(cores / 2)));
	}

	private spawnOne(): WorkerSlot | null {
		if (this.failed || typeof Worker === "undefined") return null;
		if (this.slots.length >= this.maxWorkers) return null;
		const mod = this.getModule();
		if (!mod) return null;
		this.initialized = true;

		try {
			const worker = new Worker(this.workerUrl);
			const slot: WorkerSlot = {
				worker,
				queuedBytes: 0,
				pending: new Map(),
			};
			worker.onmessage = (ev) => {
				const msg = ev.data;
				if (!msg || msg.type !== "result") return;
				const job = slot.pending.get(msg.id);
				if (!job) return;
				slot.pending.delete(msg.id);
				slot.queuedBytes = Math.max(0, slot.queuedBytes - job.bytes);
				if (msg.ok) {
					job.resolve(msg.js !== undefined ? new Uint8Array(msg.js) : msg.css);
				} else {
					job.reject(new Error(msg.error || "rewrite worker error"));
				}
			};
			worker.onerror = () => {
				this.failed = true;
				for (const job of slot.pending.values()) {
					job.reject(new Error("rewrite worker crashed"));
				}
				slot.pending.clear();
				slot.queuedBytes = 0;
			};
			worker.postMessage({ type: "init", module: mod });
			this.slots.push(slot);
			return slot;
		} catch {
			this.failed = true;
			this.terminate();
			return null;
		}
	}

	private pickSlot(): WorkerSlot | null {
		if (this.failed || typeof Worker === "undefined") return null;
		if (this.slots.length === 0) return this.spawnOne();
		let best = this.slots[0];
		for (let i = 1; i < this.slots.length; i++) {
			if (this.slots[i].queuedBytes < best.queuedBytes) {
				best = this.slots[i];
			}
		}
		// Scale up lazily only when every existing worker already has work queued
		if (best.queuedBytes > 0 && this.slots.length < this.maxWorkers) {
			const fresh = this.spawnOne();
			if (fresh) return fresh;
		}
		return best;
	}

	rewriteJs(
		bytes: Uint8Array,
		sourceUrl: string | null,
		context: ScramjetContext,
		meta: URLMeta,
		isModule: boolean,
		codecKind: SupportedCodecKind | null
	): Promise<Uint8Array> | null {
		if (!codecKind || bytes.byteLength < OFFLOAD_MIN_BYTES) return null;
		const slot = this.pickSlot();
		if (!slot) return null;

		const flagsobj: Record<string, unknown> = {};
		for (const flag of Object.keys(context.config.flags)) {
			flagsobj[flag] = flagEnabled(flag as any, context);
		}
		const initiatorOrigin = meta.initiatorOrigin ?? meta.origin.origin;
		flagsobj.incumbency = incumbencyMode(context);
		flagsobj.inlineSourcemap = true;
		flagsobj.scriptId = randomHex(16);
		flagsobj.initiatorOrigin = initiatorOrigin;
		flagsobj.handlerPrelude = "";
		flagsobj.sourcetag = randomHex(6).slice(0, 11);

		const cfgJson = {
			...context.config.globals,
			prefix: context.prefix.pathname,
			...flagsobj,
		};

		const buf =
			bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength
				? (bytes.buffer as ArrayBuffer)
				: bytes.slice().buffer;
		const id = this.nextId++;
		const jobBytes = buf.byteLength;

		return new Promise<Uint8Array>((resolve, reject) => {
			slot.queuedBytes += jobBytes;
			slot.pending.set(id, { bytes: jobBytes, resolve, reject });
			slot.worker.postMessage(
				{
					type: "js",
					id,
					cfgJson,
					js: buf,
					baseHref: meta.base.href,
					sourceUrl: sourceUrl || "(unknown)",
					isModule,
					initiatorOrigin,
					codecKind,
				},
				[buf]
			);
		});
	}

	rewriteCss(
		css: string,
		context: ScramjetContext,
		meta: URLMeta,
		codecKind: SupportedCodecKind | null
	): Promise<string> | null {
		if (!codecKind || css.length < OFFLOAD_MIN_BYTES) return null;
		const slot = this.pickSlot();
		if (!slot) return null;

		const id = this.nextId++;
		const jobBytes = css.length;
		return new Promise<string>((resolve, reject) => {
			slot.queuedBytes += jobBytes;
			slot.pending.set(id, { bytes: jobBytes, resolve, reject });
			slot.worker.postMessage({
				type: "css",
				id,
				css,
				baseHref: meta.base.href,
				originHref: meta.origin.href,
				initiatorOrigin: meta.initiatorOrigin ?? meta.origin.origin,
				prefixHref: context.prefix.href,
				codecKind,
			});
		});
	}

	terminate(): void {
		for (const slot of this.slots) {
			slot.worker.terminate();
		}
		this.slots.length = 0;
	}
}
