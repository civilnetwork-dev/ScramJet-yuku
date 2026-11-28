/**
 * Validates that built JS bundles contain no regex modifier groups such as `(?i:...)`.
 * Older WebKit builds (e.g. iOS 18) reject them at parse time, failing the entire bundle.
 */

import { readFileSync } from "node:fs";
import { glob } from "glob";
import { describe, expect, it } from "vitest";

const REGEX_MODIFIER_GROUP = /\(\?(?:[ims]+(?:-[ims]*)?|-[ims]+):/g;

describe("WebKit regex compatibility", () => {
	it("emits no regex modifier groups in built JS bundles", async () => {
		const bundles = await glob("dist/*.{js,mjs}");
		expect(bundles.length).toBeGreaterThan(0);

		const offenders: string[] = [];
		for (const bundle of bundles) {
			const matches = readFileSync(bundle, "utf8").match(REGEX_MODIFIER_GROUP);
			if (matches) {
				offenders.push(`${bundle}: ${[...new Set(matches)].join(", ")}`);
			}
		}

		expect(offenders).toEqual([]);
	});
});
