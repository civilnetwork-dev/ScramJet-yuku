import { resolve } from "node:path";
import { defineConfig } from "vitest/config";

export default defineConfig({
	resolve: {
		alias: {
			"@rewriters": resolve("src/core/shared/rewriters"),
			"@client": resolve("src/core/client"),
			"@zig": resolve("src/zig"),
			"@": resolve("src/core"),
		},
	},
	test: {
		include: [
			"tests/unit/**/*.test.ts",
			"tests/core/**/*.spec.ts",
			"tests/ci/**/*.test.ts",
			"tests/tools/**/*.test.{ts,mjs}",
		],
		exclude: ["tests/runway/**", "node_modules/**", "dist/**"],
	},
});
