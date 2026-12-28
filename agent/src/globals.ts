import { Buffer } from "./buffer";
import { URL, URLSearchParams } from "./url";

// Script code names these without importing them, so it finds the ones the agent hands it and `instanceof` holds.
export function setGlobals() {
  Object.assign(globalThis, { Buffer, URL, URLSearchParams });
}
