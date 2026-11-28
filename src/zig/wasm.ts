/**
 * Linear-memory bridge to the unified Zig WebAssembly binary
 * (`dist/scramjet.wasm`). Rewrites run in the page's realm as well as the
 * service worker's, so everything here goes through snapshotted intrinsics:
 * a page that replaces `Uint8Array.prototype.set` or the `buffer` getter
 * cannot intercept what is handed to the rewriter or read back from it.
 */
import {
	ArrayBuffer_isView,
	Error,
	Function_call,
	Object_create,
	TextDecoder_decode,
	TextEncoder_encode,
	TypedArray_prototype_byteLength,
	TypedArray_set,
	TypedArray_slice,
	TypedArray_subarray,
	WebAssembly_Instance,
	WebAssembly_Memory_prototype_buffer,
	WebAssembly_Module,
	_Uint8Array,
} from "@/shared/snapshot";

export interface ScramjetWasmExports {
	memory: WebAssembly.Memory;
	sj_alloc(len: number): number;
	sj_free(ptr: number, len: number): void;
	sj_reset_arena(): void;
	sj_result_ptr(): number;
	sj_result_len(): number;
	sj_map_ptr(): number;
	sj_map_len(): number;
	sj_tag_ptr(): number;
	sj_tag_len(): number;
	sj_errors_ptr(): number;
	sj_errors_len(): number;
	sj_js_rewrite(
		cfgPtr: number,
		cfgLen: number,
		jsPtr: number,
		jsLen: number,
		basePtr: number,
		baseLen: number,
		srcPtr: number,
		srcLen: number,
		isModule: number
	): number;
	sj_js_unrewrite(
		jsPtr: number,
		jsLen: number,
		mapPtr: number,
		mapLen: number
	): number;
	sj_css_may_hold_url(cssPtr: number, cssLen: number): number;
	sj_css_rewrite(cssPtr: number, cssLen: number): number;
	sj_css_unrewrite(cssPtr: number, cssLen: number): number;
	sj_css_transform(
		cssPtr: number,
		cssLen: number,
		optsPtr: number,
		optsLen: number
	): number;
	sj_html_parse_to_bin(htmlPtr: number, htmlLen: number, flags: number): number;
	sj_registrable_domain(hostPtr: number, hostLen: number): number;
	sj_parse_domain(
		hostPtr: number,
		hostLen: number,
		includePrivate: number
	): number;
	sj_is_loopback_host(hostPtr: number, hostLen: number): number;
	sj_cookie_parse(ptr: number, len: number): number;
	sj_cookie_split(ptr: number, len: number): number;
	sj_semver_compatible(
		expPtr: number,
		expLen: number,
		actPtr: number,
		actLen: number
	): number;
	sj_semver_satisfies(
		verPtr: number,
		verLen: number,
		rangePtr: number,
		rangeLen: number
	): number;
	sj_deepmerge_json(
		tgtPtr: number,
		tgtLen: number,
		srcPtr: number,
		srcLen: number,
		strategy: number
	): number;
	sj_xor_transform(ptr: number, len: number): number;
	sj_percent_encode(ptr: number, len: number): number;
	sj_percent_decode(ptr: number, len: number): number;
	sj_base64_encode(ptr: number, len: number): number;
	sj_base64_decode(ptr: number, len: number): number;
	sj_parse_refresh(ptr: number, len: number): number;
	sj_rewrite_srcset(ptr: number, len: number): number;
	sj_sniff_encoding(
		bytesPtr: number,
		bytesLen: number,
		ctPtr: number,
		ctLen: number
	): number;
}

/**
 * Answers a call the rewriter makes back into JS: `kind` says what for
 * (`0` encode an import, `3` encode a module import, `1` rewrite and `2`
 * unrewrite a CSS URL).
 */
export type HostCallback = (kind: number, input: string) => string;

const MAGIC = [0x00, 0x61, 0x73, 0x6d]; // \0asm

// linear memory only ever grows, so an instance that went past this for one
// big rewrite is swapped for a fresh one. A worker or the service worker
// rewrites whole bundles and gets more room
const isWorkerLike =
	typeof (globalThis as { importScripts?: unknown }).importScripts ===
	"function";
const MAX_LINEAR_MEM_BYTES = isWorkerLike
	? 128 * 1024 * 1024
	: 96 * 1024 * 1024;

let cachedBytes: Uint8Array | undefined;
let cachedModule: WebAssembly.Module | undefined;

function byteLength(view: Uint8Array): number {
	return Function_call(TypedArray_prototype_byteLength, view) as number;
}

export class WasmRuntime {
	exports!: ScramjetWasmExports;
	inUse = false;
	private memBuf: ArrayBuffer | null = null;
	private memU8: Uint8Array | null = null;
	private activeCallback: HostCallback | null = null;
	/** what the callback threw, rethrown once the rewriter call returns */
	private callbackError: { error: unknown } | null = null;

	constructor(private mod: WebAssembly.Module) {
		this.instantiate();
	}

	private instantiate() {
		const imports = Object_create(null);
		const sj = Object_create(null);
		sj.sj_host_callback = (
			kind: number,
			inPtr: number,
			inLen: number,
			outPtr: number,
			outCap: number
		): number => {
			const cb = this.activeCallback;
			if (!cb || this.callbackError) return 0;
			let encoded: Uint8Array;
			try {
				encoded = TextEncoder_encode(cb(kind, this.readString(inPtr, inLen)));
			} catch (error) {
				// a throw can't unwind through the rewriter's frames without
				// leaving it mid-call, so it is held and rethrown after
				this.callbackError = { error };

				return 0;
			}
			const len = byteLength(encoded);
			if (len > outCap) return -len;
			TypedArray_set(this.u8(), encoded, outPtr);

			return len;
		};
		imports.sj = sj;
		const inst = new WebAssembly_Instance(this.mod, imports);
		this.exports = inst.exports as unknown as ScramjetWasmExports;
		this.memBuf = null;
		this.memU8 = null;
	}

	u8(): Uint8Array {
		const buf = Function_call(
			WebAssembly_Memory_prototype_buffer,
			this.exports.memory
		) as ArrayBuffer;
		if (buf !== this.memBuf || this.memU8 === null) {
			this.memBuf = buf;
			this.memU8 = new _Uint8Array(buf);
		}

		return this.memU8;
	}

	/** copies `bytes` into a fresh allocation; free it with {@link free} */
	writeBytes(bytes: Uint8Array): [number, number] {
		const len = byteLength(bytes);
		// never a null pointer, even for nothing: the rewriter reads its
		// inputs as slices, which can't start at address 0
		const ptr = this.exports.sj_alloc(len || 1);
		if (ptr === 0) throw new Error("scramjet.wasm allocation failed");
		TypedArray_set(this.u8(), bytes, ptr);

		return [ptr, len];
	}

	writeString(str: string): [number, number] {
		return this.writeBytes(TextEncoder_encode(str));
	}

	free(ptr: number, len: number): void {
		if (ptr !== 0) this.exports.sj_free(ptr, len || 1);
	}

	readBytesCopy(ptr: number, len: number): Uint8Array {
		if (len <= 0) return new _Uint8Array(0);

		return TypedArray_slice(this.u8(), ptr, ptr + len);
	}

	readString(ptr: number, len: number): string {
		if (len <= 0) return "";

		return TextDecoder_decode(TypedArray_subarray(this.u8(), ptr, ptr + len));
	}

	readResultBytes(): Uint8Array {
		return this.readBytesCopy(
			this.exports.sj_result_ptr(),
			this.exports.sj_result_len()
		);
	}

	readResultString(): string {
		return this.readString(
			this.exports.sj_result_ptr(),
			this.exports.sj_result_len()
		);
	}

	/**
	 * Runs `fn` with `cb` answering the rewriter's calls back into JS. If `cb`
	 * threw, that is what this throws, after the rewriter has returned.
	 */
	withCallback<T>(cb: HostCallback | null, fn: () => T): T {
		const prev = this.activeCallback;
		const prevError = this.callbackError;
		this.activeCallback = cb;
		this.callbackError = null;
		try {
			const ret = fn();
			if (this.callbackError) throw this.callbackError.error;

			return ret;
		} finally {
			this.activeCallback = prev;
			this.callbackError = prevError;
		}
	}

	/** swaps in a fresh instance once this one's memory has grown past its budget */
	maybeRecycle(): void {
		if (byteLength(this.u8()) > MAX_LINEAR_MEM_BYTES) this.instantiate();
	}
}

const pool: WasmRuntime[] = [];

export function setWasmBytes(input: Uint8Array | ArrayBuffer): void {
	const u8 = ArrayBuffer_isView(input)
		? (input as Uint8Array)
		: new _Uint8Array(input);
	let magic = byteLength(u8) >= 4;
	for (let i = 0; magic && i < 4; i++) magic = u8[i] === MAGIC[i];
	if (!magic) {
		throw new Error(
			"scramjet.wasm does not start with the \\0asm magic bytes (was it fetched correctly?)"
		);
	}
	cachedBytes = u8;
	cachedModule = new WebAssembly_Module(u8 as unknown as BufferSource);
	pool.length = 0;
}

export function setWasmModule(mod: WebAssembly.Module): void {
	cachedModule = mod;
	pool.length = 0;
}

export function getWasmModule(): WebAssembly.Module | undefined {
	return cachedModule;
}

export function getWasmBytes(): Uint8Array | undefined {
	return cachedBytes;
}

export function isWasmReady(): boolean {
	return cachedModule !== undefined;
}

/**
 * Runs `fn` on an instance no other call is using. A call that re-enters
 * the rewriter from one of its callbacks gets an instance of its own, since
 * each call starts by resetting its instance's scratch memory.
 */
export function withRuntime<T>(fn: (rt: WasmRuntime) => T): T {
	if (!cachedModule) {
		throw new Error("scramjet.wasm not initialized (was setWasm called?)");
	}
	let rt: WasmRuntime | undefined;
	for (let i = 0; i < pool.length; i++) {
		if (!pool[i].inUse) {
			rt = pool[i];
			break;
		}
	}
	if (!rt) {
		rt = new WasmRuntime(cachedModule);
		pool[pool.length] = rt;
	}
	rt.maybeRecycle();
	rt.inUse = true;
	try {
		return fn(rt);
	} finally {
		rt.inUse = false;
	}
}
