/**
 * `EVENT_HANDLER_INTERFACES` against the browser: an interface Chromium
 * exposes with an `on<type>` handler for a type `shared/event.ts` rewrites,
 * and that the list misses, has that handler go unwrapped.
 */
import { afterAll, beforeAll, expect, test } from "vitest";
import { chromium, type Browser } from "playwright";
import { EVENT_HANDLER_INTERFACES } from "@client/eventHandlerInterfaces";

let browser: Browser;
beforeAll(async () => {
	browser = await chromium.launch({ headless: true });
}, 60_000);
afterAll(async () => {
	await browser?.close();
});

test("every interface carrying a rewritten on<type> handler is listed", async () => {
	const page = await browser.newPage();
	try {
		// a secure context, or the [SecureContext] interfaces are not there
		await page.route("https://handlers.test/**", (route) =>
			route.fulfill({ contentType: "text/html", body: "<!doctype html>" })
		);
		await page.goto("https://handlers.test/");
		const { secure, found } = await page.evaluate(() => {
			const found: string[] = [];
			for (const name of Object.getOwnPropertyNames(window)) {
				const ctor = Object.getOwnPropertyDescriptor(window, name)?.value;
				const proto = typeof ctor === "function" && ctor.prototype;
				if (!proto) continue;
				for (const type of ["message", "hashchange", "storage"]) {
					const d = Object.getOwnPropertyDescriptor(proto, "on" + type);
					if (d?.get && d.set && d.configurable) {
						found.push(name);
						break;
					}
				}
			}

			return { secure: isSecureContext, found };
		});

		expect(secure).toBe(true);
		const missing = found.filter(
			(name) => name !== "WebSocket" && !EVENT_HANDLER_INTERFACES.includes(name)
		);
		expect(missing).toEqual([]);
	} finally {
		await page.close();
	}
});
