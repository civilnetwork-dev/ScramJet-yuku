// a member target in a destructuring assignment is a member assignment
var w = window;
({ a: w.location } = { a: "x" });
[w.location] = ["y"];
