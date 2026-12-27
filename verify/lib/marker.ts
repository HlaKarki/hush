// Page scripts that only say whose they are. The first follows hush-agent's own: it runs once per document and __hushOff takes it out.
export const markerScripts = (name: string) => ({
  script: `(() => {
    if (globalThis.__hush) return;
    globalThis.__hush = () => ${JSON.stringify(name)};
    globalThis.__hushOff = () => { delete globalThis.__hush; delete globalThis.__hushOff; };
  })()`,
  hook: `globalThis.marker = ${JSON.stringify(name)}`,
});
