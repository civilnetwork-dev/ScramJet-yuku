import { ScramjetClient } from "@client/index";
import { Arguments, Returns } from "@client/webidl";

/**
 * A proxied page in a frame has its view transitions skipped before they
 * capture anything. The page sees what any skipped transition gives it: its
 * update callback still runs, `ready` rejects and `finished` resolves.
 *
 * A proxied page is usually a frame of the embedder's page, sharing its
 * process, and Chrome kills that whole tab when such a frame, scrollbars
 * shown, captures a transition: `Check failed:
 * !resource_to_node.contains(node.view_transition_element_resource_id)` in
 * cc/trees/draw_property_utils.cc, STATUS_BREAKPOINT on Windows. YouTube starts
 * one the moment a video or an ad begins to play. The same page at the top
 * of its tab transitions without trouble, so a top-level one keeps them.
 */
export default function (client: ScramjetClient, self: Self) {
	// the real top, not the one the page is shown
	if (new client.native.window(self).top === self) return;

	client.Intercept(
		class extends Document {
			// "optional (ViewTransitionUpdateCallback or StartViewTransitionOptions)",
			// left to the native: a call this rejected would run unskipped
			@Arguments("optional any")
			@Returns("ViewTransition")
			startViewTransition(callbackOptions?: any): ViewTransition {
				const transition = super.startViewTransition(callbackOptions);
				transition.skipTransition();

				return transition;
			}
		}
	);

	// a scoped transition, where the browser has one, captures the same way
	client.Intercept(
		class extends Element {
			@Arguments("optional any")
			@Returns("ViewTransition")
			startViewTransition(callbackOptions?: any): ViewTransition {
				const transition = super.startViewTransition(callbackOptions);
				transition.skipTransition();

				return transition;
			}
		}
	);
}
