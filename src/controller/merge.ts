/**
 * `@fastify/deepmerge`'s default merge, which the controller's configs went
 * through: plain objects merge key by key, arrays concatenate, and anything
 * that isn't an object - a codec's `encode`, say - is taken as it is. The
 * result shares nothing mergeable with either input.
 */

function isMergeable(value: unknown): value is object {
	return (
		typeof value === "object" &&
		value !== null &&
		!(value instanceof RegExp) &&
		!(value instanceof Date)
	);
}

const isPrototypeKey = (key: string) =>
	key === "constructor" || key === "prototype" || key === "__proto__";

function clone<T>(value: T): T {
	if (!isMergeable(value)) return value;
	if (Array.isArray(value)) return value.map(clone) as T;

	const result: Record<string, unknown> = {};
	for (const key of Object.keys(value)) {
		if (!isPrototypeKey(key)) result[key] = clone((value as any)[key]);
	}

	return result as T;
}

import { isWasmReady, zigDeepMergeJson } from "@/index";

function isPlainJsonTree(value: unknown): boolean {
	if (
		value === null ||
		typeof value === "string" ||
		typeof value === "number" ||
		typeof value === "boolean"
	) {
		return true;
	}
	if (typeof value !== "object") return false;
	if (value instanceof RegExp || value instanceof Date) return false;
	if (Array.isArray(value)) return value.every(isPlainJsonTree);
	for (const key of Object.keys(value)) {
		if (isPrototypeKey(key)) return false;
		if (!isPlainJsonTree((value as Record<string, unknown>)[key])) return false;
	}

	return true;
}

export function deepMerge<T>(target: T, source: unknown): T {
	if (
		isWasmReady() &&
		typeof target === "object" &&
		target !== null &&
		typeof source === "object" &&
		source !== null &&
		isPlainJsonTree(target) &&
		isPlainJsonTree(source)
	) {
		return JSON.parse(
			zigDeepMergeJson(JSON.stringify(target), JSON.stringify(source), "concat")
		) as T;
	}
	if (typeof source !== "object" || source === null) return source as T;
	if (!isMergeable(target)) return clone(source) as T;

	const sourceIsArray = Array.isArray(source);
	if (sourceIsArray && Array.isArray(target)) {
		return [...target.map(clone), ...source.map(clone)] as T;
	}
	if (sourceIsArray !== Array.isArray(target)) return clone(source) as T;

	const result: Record<string, unknown> = {};
	const targetKeys = Object.keys(target);
	const sourceKeys = Object.keys(source);
	for (const key of targetKeys) {
		if (!isPrototypeKey(key) && !sourceKeys.includes(key)) {
			result[key] = clone((target as any)[key]);
		}
	}
	for (const key of sourceKeys) {
		if (isPrototypeKey(key)) continue;
		if (key in target) {
			// a key the target only inherits is dropped, as deepmerge does
			if (targetKeys.includes(key)) {
				result[key] = deepMerge((target as any)[key], (source as any)[key]);
			}
		} else {
			result[key] = clone((source as any)[key]);
		}
	}

	return result as T;
}
