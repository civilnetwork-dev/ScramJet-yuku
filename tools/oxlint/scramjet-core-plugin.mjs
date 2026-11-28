import noGlobalsPlugin from "./no-globals-plugin.mjs";
import noInstanceofPlugin from "./no-instanceof-plugin.mjs";
import poisonedCtxPlugin from "./poisoned-ctx-plugin.mjs";
import brandCheckPlugin from "./brand-check-plugin.mjs";
import noUnsafeIterationPlugin from "./no-unsafe-iteration-plugin.mjs";

const scramjetCorePlugin = {
	meta: {
		name: "scramjet-core",
	},
	rules: {
		...noGlobalsPlugin.rules,
		...noInstanceofPlugin.rules,
		...poisonedCtxPlugin.rules,
		...brandCheckPlugin.rules,
		...noUnsafeIterationPlugin.rules,
	},
};

export default scramjetCorePlugin;
