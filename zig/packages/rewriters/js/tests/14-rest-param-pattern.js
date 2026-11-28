// a rest parameter's pattern is a pattern like the others
function f(...[a = location]) {
	check(a);
}
f();
