/**
 * The interfaces whose prototype carries an `on<type>` event handler for a
 * type `shared/event.ts` rewrites (its `handlers`: `onmessage`, `onhashchange`
 * and `onstorage`). The global carries all three itself and is not listed.
 *
 * Listed rather than found: finding them meant reading every global, which
 * made the browser build all ~1,200 of its lazy interface objects in every
 * document and worker, some 6 ms each in Chrome. A name this engine does not
 * expose is skipped. `tests/tools/event-handler-interfaces.test.ts` scans
 * Chromium's globals and fails on any interface missing here.
 *
 * No `WebSocket`: scramjet fakes it, see `shared/event.ts`.
 */
export const EVENT_HANDLER_INTERFACES: readonly string[] = [
	// the rest of WindowEventHandlers
	"HTMLBodyElement",
	"HTMLFrameSetElement",
	// onmessage
	"BroadcastChannel",
	"EventSource",
	"MediaKeySession",
	"MessagePort",
	"PresentationConnection",
	"RTCDataChannel",
	"ServiceWorkerContainer",
	"Worker",
];
