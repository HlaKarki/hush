import { mkdirSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import { lsregister, repo, runDir, teamOf } from "./hush";

const run = (cmd: string[]) => {
  const done = Bun.spawnSync(cmd);
  if (done.exitCode !== 0) throw new Error(`${cmd[0]} exited ${done.exitCode}: ${done.stderr.toString().trim()}`);
  return done.stdout.toString().trim();
};

function teamIdentity() {
  const valid = [...run(["security", "find-identity", "-v", "-p", "codesigning"]).matchAll(/^ *\d+\) ([0-9A-F]+) "(.*)"$/gm)].map(m => ({ hash: m[1]!, name: m[2]! }));
  const named = process.env.HUSH_SIGN_IDENTITY;
  const choices = valid.filter(v => named ? v.hash === named || v.name === named : v.name.startsWith("Apple Development: "));
  const names = [...new Set(choices.map(v => v.name))];
  if (names.length !== 1) throw new Error(`the keychain has ${names.length} matching signing identities, so name one in HUSH_SIGN_IDENTITY`);
  return named ?? choices[0]!.hash;
}

// open -a hands a link to any running app with the bundle's id, and every checkout's build shares that id, so a link test runs
// a copy whose id names this checkout and sends its links there.
export function ownCopy(source: string) {
  const plist = (app: string) => join(app, "Contents", "Info.plist");
  const idOf = (app: string) => run(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", plist(app)]);
  const own = idOf(source).replace(/(\.debug)?$/, `.l${Bun.hash(import.meta.dir).toString(16).slice(0, 6)}$1`);
  const app = join(runDir, "own-app", basename(source));
  rmSync(app, { recursive: true, force: true });
  mkdirSync(dirname(app), { recursive: true });
  run(["/bin/cp", "-Rc", source, app]);
  run(["/usr/libexec/PlistBuddy", "-c", `Set :CFBundleIdentifier ${own}`, plist(app)]);
  // The new id breaks the old seal, so the copy is signed again the way the build was: by the same team, which keeps its app
  // group valid, or ad hoc.
  run(["codesign", "--force", "--sign", teamOf(source) ? teamIdentity() : "-", "--preserve-metadata=entitlements,flags,runtime", app]);
  const id = idOf(app);
  return {
    app,
    id,
    // The pids of every running app that answers to the copy's id, which is where open sends a link.
    pids: () => (run(["lsappinfo", "find", `bundleid=${id}`]).match(/ASN:0x[0-9a-f]+-0x[0-9a-f]+/g) ?? [])
      .map(asn => Number(run(["lsappinfo", "info", "-only", "pid", asn]).match(/pid = (\d+)/)?.[1])),
    open: (args: string[]) => Bun.spawnSync(["open", "-g", "-a", app, ...args]).exitCode,
    drop: () => {
      Bun.spawnSync([lsregister, "-u", app]);
      rmSync(dirname(app), { recursive: true, force: true });
      // WebKit names its own folders in ~/Library after the bundle id, so the copy's id would leave a set behind.
      for (const kind of ["WebKit", "Caches", "HTTPStorages"]) rmSync(join(homedir(), "Library", kind, id), { recursive: true, force: true });
    },
  };
}
