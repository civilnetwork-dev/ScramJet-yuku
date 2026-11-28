/**
 * Virtual ServiceWorkerContainer isolation.
 *
 * Without this, a proxied site calling `navigator.serviceWorker.register(...)`
 * hits the proxy host directly (leaking the URL outside the proxy or
 * overwriting ScramJet's own service worker), and `controller` /
 * `getRegistrations()` exposes ScramJet's real `/sw.js` to the page.
 *
 * This intercepts `ServiceWorkerContainer` per-origin:
 * - Enforces same-origin script and scope rules (throwing SecurityError for
 *   cross-origin scripts, closing the `sw-register` leak vector).
 * - Fetches the script strictly through the proxy (`client.rewriteUrl`).
 * - Maintains per-origin virtual registrations and hides ScramJet's real SW.
 */

import { ScramjetClient } from "@client/index";
import { Arguments, Returns, Type } from "@client/webidl";
import {
	Object_create,
	Promise_resolve,
	String,
	String_startsWith,
	_Map,
	_URL,
} from "@/shared/snapshot";

type VirtualRegistrationRecord = {
	scope: string;
	scriptURL: string;
	registration: ServiceWorkerRegistration;
};

// Shared across same-tab frames via module closure (isolated by siteOrigin key)
const registrationsByOrigin = new _Map<
	string,
	_Map<string, VirtualRegistrationRecord>
>();

export const enabled = (_client: ScramjetClient, self: Self) =>
	"ServiceWorkerContainer" in self;

export default function (client: ScramjetClient, self: Self) {
	const nativeGlobal = new client.native.window(self);

	const originStore = (): _Map<string, VirtualRegistrationRecord> => {
		const key = client.siteOrigin ?? "null";
		let store = registrationsByOrigin.get(key);
		if (!store) {
			store = new _Map();
			registrationsByOrigin.set(key, store);
		}
		return store;
	};

	const matchRegistration = (
		urlHref: string
	): VirtualRegistrationRecord | undefined => {
		const store = originStore();
		let best: VirtualRegistrationRecord | undefined;
		store.forEach((rec) => {
			if (
				String_startsWith(urlHref, rec.scope) &&
				(!best || rec.scope.length > best.scope.length)
			) {
				best = rec;
			}
		});
		return best;
	};

	const makeVirtualWorker = (scriptURL: string): ServiceWorker => {
		const et = new nativeGlobal.EventTarget();
		const worker: Record<string, unknown> = Object_create(et);
		worker.scriptURL = scriptURL;
		worker.state = "activated";
		worker.onstatechange = null;
		worker.onerror = null;
		worker.postMessage = () => {};
		return worker as unknown as ServiceWorker;
	};

	const makeVirtualRegistration = (
		scope: string,
		scriptURL: string
	): VirtualRegistrationRecord => {
		const active = makeVirtualWorker(scriptURL);
		const et = new nativeGlobal.EventTarget();
		const reg: Record<string, unknown> = Object_create(et);
		reg.scope = scope;
		reg.installing = null;
		reg.waiting = null;
		reg.active = active;
		reg.updateViaCache = "imports";
		reg.onupdatefound = null;
		reg.update = () => Promise_resolve(reg);
		reg.unregister = () => {
			const store = originStore();
			const existed = store.has(scope);
			store.delete(scope);
			return Promise_resolve(existed);
		};
		return {
			scope,
			scriptURL,
			registration: reg as unknown as ServiceWorkerRegistration,
		};
	};

	client.Intercept(
		class extends ServiceWorkerContainer {
			@Type("ServiceWorker?")
			get controller(): ServiceWorker | null {
				void super.controller;
				const rec = matchRegistration(client.url.href);
				return rec ? rec.registration.active : null;
			}

			@Type("Promise<ServiceWorkerRegistration>")
			get ready(): Promise<ServiceWorkerRegistration> {
				void super.controller;
				const rec = matchRegistration(client.url.href);
				if (rec) return Promise_resolve(rec.registration);
				// Native Chrome keeps `ready` pending until a registration controls the page
				return new nativeGlobal.Promise(
					() => {}
				) as Promise<ServiceWorkerRegistration>;
			}

			@Arguments("USVString", "optional RegistrationOptions")
			@Returns("Promise<ServiceWorkerRegistration>")
			async register(
				scriptURL: string,
				options?: RegistrationOptions
			): Promise<ServiceWorkerRegistration> {
				void super.controller;

				const origin = client.siteOrigin;
				if (!origin || origin === "null") {
					throw client.errors.domException("SecurityError", {
						execute: "register",
						on: "ServiceWorkerContainer",
						detail: "Failed to register a ServiceWorker: The origin is opaque.",
					});
				}

				let resolvedScript: _URL;
				try {
					resolvedScript = new _URL(String(scriptURL), client.url.href);
				} catch {
					throw client.errors.typeError({
						execute: "register",
						on: "ServiceWorkerContainer",
						detail: `Failed to parse script URL '${scriptURL}'.`,
					});
				}

				if (resolvedScript.origin !== origin) {
					throw client.errors.domException("SecurityError", {
						execute: "register",
						on: "ServiceWorkerContainer",
						detail: `The origin of the provided scriptURL ('${resolvedScript.origin}') does not match the current origin ('${origin}').`,
					});
				}

				let scopeUrl: _URL;
				if (
					options &&
					typeof options === "object" &&
					options.scope !== undefined
				) {
					try {
						scopeUrl = new _URL(String(options.scope), client.url.href);
					} catch {
						throw client.errors.typeError({
							execute: "register",
							on: "ServiceWorkerContainer",
							detail: `Failed to parse scope URL '${options.scope}'.`,
						});
					}
					if (scopeUrl.origin !== origin) {
						throw client.errors.domException("SecurityError", {
							execute: "register",
							on: "ServiceWorkerContainer",
							detail: `The origin of the provided scope ('${scopeUrl.origin}') does not match the current origin ('${origin}').`,
						});
					}
				} else {
					scopeUrl = new _URL("./", resolvedScript.href);
				}

				// Fetch the service worker script through the proxy (never leaking directly)
				const proxied = client.rewriteUrl(resolvedScript.href);
				const resp = await nativeGlobal.fetch(proxied);
				if (!resp.ok) {
					throw client.errors.typeError({
						execute: "register",
						on: "ServiceWorkerContainer",
						detail: `A bad HTTP response code (${resp.status}) was received when fetching the script.`,
					});
				}

				const record = makeVirtualRegistration(
					scopeUrl.href,
					resolvedScript.href
				);
				originStore().set(scopeUrl.href, record);

				return record.registration;
			}

			@Arguments("optional USVString")
			@Returns("Promise<ServiceWorkerRegistration?>")
			async getRegistration(
				clientURL?: string
			): Promise<ServiceWorkerRegistration | undefined> {
				void super.controller;
				const target =
					clientURL !== undefined
						? new _URL(String(clientURL), client.url.href).href
						: client.url.href;
				return matchRegistration(target)?.registration;
			}

			@Arguments()
			@Returns("Promise<sequence<ServiceWorkerRegistration>>")
			async getRegistrations(): Promise<readonly ServiceWorkerRegistration[]> {
				void super.controller;
				const list: ServiceWorkerRegistration[] = [];
				originStore().forEach((rec) => {
					list[list.length] = rec.registration;
				});
				return list;
			}
		}
	);
}
