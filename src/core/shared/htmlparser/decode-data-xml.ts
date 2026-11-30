// Generated using scripts/write-decode-map.ts

import { decodeBase64 } from "./decode-base64";
let tree: Uint16Array | undefined;
/**
 * Packed XML decode trie data, decoded the first time a tokenizer needs
 * it rather than in every realm that loads the parser.
 */
export const xmlDecodeTree = (): Uint16Array =>
    (tree ??= decodeBase64(
    "AAJhZ2xxBwARABMAFQBtAg0AAAAAAA8AcAAmYG8AcwAnYHQAPmB0ADxg9SFvdCJg",
    ));
