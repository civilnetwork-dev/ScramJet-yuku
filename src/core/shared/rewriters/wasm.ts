// i am a cat. i like to be petted. i like to be fed. i like to be
import {
	getWasmModule,
	isWasmReady,
	setWasmBytes,
	setWasmModule,
} from "@zig/wasm";
import { ArrayBuffer_isView } from "@/shared/snapshot";

/**
 * Hand scramjet the bytes or a pre-compiled `WebAssembly.Module` of
 * `scramjet.wasm`, the Zig build of every rewriter and client package.
 * Passing an already-compiled module avoids recompiling WASM in subframes
 * and workers, and works across realms without `instanceof`.
 */
export function setWasm(input: Uint8Array | ArrayBuffer | WebAssembly.Module) {
	if (
		ArrayBuffer_isView(input) ||
		(typeof input === "object" &&
			input !== null &&
			typeof (input as ArrayBuffer).byteLength === "number")
	) {
		setWasmBytes(input as Uint8Array | ArrayBuffer);
	} else {
		setWasmModule(input as WebAssembly.Module);
	}
}

export { getWasmModule, isWasmReady };
export {
	zigBase64Decode,
	zigBase64Encode,
	zigDeepMergeJson,
	zigIsLoopbackHost,
	zigParseDeclarativeRefresh,
	zigParseDomain,
	zigParseSetCookie,
	zigPercentDecode,
	zigPercentEncode,
	zigRegistrableDomain,
	zigRewriteSrcset,
	zigSemverCompatible,
	zigSemverSatisfies,
	zigSniffEncoding,
	zigSplitCookiesString,
	zigXorTransform,
} from "@zig/packages";
