// sj-bench's testharnessreport.js, served in place of WPT's: every test
// reports its results to the bench server under the id its URL carries. A
// proxied test reports through the proxy, as any of its requests would.
(function () {
	var id = new URLSearchParams(location.search).get("__wpt");
	if (!id || typeof add_completion_callback !== "function") return;
	add_completion_callback(function (tests, status) {
		var body = JSON.stringify({
			id: id,
			status: status.status,
			message: status.message || null,
			tests: tests.map(function (t) {
				return { name: t.name, status: t.status, message: t.message || null };
			}),
		});
		fetch("/__bench/wpt-result", { method: "POST", body: body, keepalive: true }).catch(
			function () {}
		);
	});
})();
