/** Script driven motion is off with "reduce motion"; CSS motion is switched off in layout.css. */
export const motionMs = (ms: number): number => (globalThis.matchMedia?.('(prefers-reduced-motion: reduce)').matches ? 0 : ms);
