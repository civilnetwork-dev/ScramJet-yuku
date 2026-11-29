import { basicTest } from "../testcommon.ts";

// Chrome kills a tab whose same-process frame captures a view transition with
// scrollbars shown (cc/trees/draw_property_utils.cc,
// `!resource_to_node.contains(...)`): YouTube's player did it on every play.
// Scramjet skips transitions in a frame, and the harness runs each page in
// one, so this checks the skip: the update lands, and `ready` rejects as it
// does for any skipped transition. Without the skip the harness's frame
// either crashes or has Chrome abort the transition (InvalidStateError).
export default [
	basicTest({
		name: "view-transition-skipped-in-frame",
		scramjetOnly: true,
		js: `
			// tall enough for the frame to scroll, which is what crashed
			document.body.style.height = "300vh";
			await new Promise((r) => requestAnimationFrame(() => r()));

			let ran = false;
			const transition = document.startViewTransition(() => {
				ran = true;
				document.body.dataset.updated = "1";
			});
			const ready = transition.ready.then(
				() => "resolved",
				(e) => "rejected " + e.name
			);
			await transition.finished;
			assert(ran, "the update callback ran");
			assertEqual(document.body.dataset.updated, "1", "the update landed");
			assertEqual(await ready, "rejected AbortError", "the transition was skipped");

			if (Element.prototype.startViewTransition) {
				const scoped = document.body.startViewTransition(() => {});
				await scoped.finished;
				assertEqual(
					await scoped.ready.then(() => "resolved", (e) => "rejected " + e.name),
					"rejected AbortError",
					"a scoped transition was skipped"
				);
			}
		`,
	}),
];
