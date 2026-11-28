// one unsafe shorthand does not end the object's rewrite
var o = { location, x: location, y: top };
check(o.location);
check(o.x);
check(o.y);
