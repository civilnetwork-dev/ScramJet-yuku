// the object of a computed `new` callee is code like any other
function g(v) {
	check(v);
	return { F: function () {} };
}
new (g(top))["F"]();
new (g(location))[`F`]();
