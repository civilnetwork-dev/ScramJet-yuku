/**
 * Every module under `dom/`, `shared/` and `worker/`, each list sorted by
 * path. Generated at build time by `clientModulesPlugin` in
 * `rolldown.config.ts`; `ScramjetClient.hook()` installs the ones that
 * apply to its realm.
 */
declare module "virtual:scramjet-client-modules" {
	const modules: {
		readonly dom: readonly unknown[];
		readonly shared: readonly unknown[];
		readonly worker: readonly unknown[];
	};
	export default modules;
}
