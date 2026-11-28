import { isWasmReady, zigSemverCompatible } from "@/index";

/**
 * The version checks the controller and utils make against the scramjet
 * runtime they are loaded with. Uses the Zig SemVer 2.0.0 package in WASM
 * when initialized, with a lightweight pre-WASM fallback for startup checks.
 */

interface ParsedVersion {
	major: number;
	minor: number;
	patch: number;
	prerelease: string[];
	/** the version as semver normalizes it: no `v`, no build metadata */
	version: string;
}

// SemVer 2.0.0, as `semver.parse` takes it: an optional `v`, then
// MAJOR.MINOR.PATCH without leading zeros, an optional prerelease and build
const NUMERIC = "0|[1-9]\\d*";
const PRERELEASE_ID = `(?:${NUMERIC}|\\d*[a-zA-Z-][a-zA-Z0-9-]*)`;
const SEMVER = new RegExp(
	`^v?(${NUMERIC})\\.(${NUMERIC})\\.(${NUMERIC})` +
		`(?:-(${PRERELEASE_ID}(?:\\.${PRERELEASE_ID})*))?` +
		`(?:\\+[0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*)?$`
);

function parseVersion(input: string): ParsedVersion | null {
	const m = SEMVER.exec(input.trim());
	if (!m) return null;
	const [major, minor, patch] = [+m[1], +m[2], +m[3]];
	if (
		major > Number.MAX_SAFE_INTEGER ||
		minor > Number.MAX_SAFE_INTEGER ||
		patch > Number.MAX_SAFE_INTEGER
	) {
		return null;
	}
	const prerelease = m[4] ? m[4].split(".") : [];

	return {
		major,
		minor,
		patch,
		prerelease,
		version:
			`${major}.${minor}.${patch}` +
			(prerelease.length ? `-${prerelease.join(".")}` : ""),
	};
}

/**
 * Release versions are compatible if major.minor match (any patch);
 * prerelease versions must match exactly.
 */
export function isVersionCompatible(expected: string, actual: string): boolean {
	if (isWasmReady()) return zigSemverCompatible(expected, actual);

	const e = parseVersion(expected);
	const a = parseVersion(actual);
	if (!e || !a) return false;

	if (e.prerelease.length > 0 || a.prerelease.length > 0) {
		return e.version === a.version;
	}

	return e.major === a.major && e.minor === a.minor;
}

/** The range {@link isVersionCompatible} accepts, e.g. 2.0.x for 2.0.67. */
export function compatibleRange(expected: string): string {
	const e = parseVersion(expected);
	if (!e) return expected;

	// prerelease versions have to match exactly
	if (e.prerelease.length > 0) return e.version;

	return `${e.major}.${e.minor}.x`;
}
