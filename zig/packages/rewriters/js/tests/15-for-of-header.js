// a for-of header binding `location` assigns it through $tryset on every
// iteration, read off the object through $sj_location
for (var { location } of [{ location: "j" }]) {
	assert(lastSet === "j");
}
for (location of ["k"]) {
	assert(lastSet === "k");
}
