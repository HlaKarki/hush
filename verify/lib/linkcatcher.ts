import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";
const source = join(import.meta.dir, "LinkCatcher.swift");
const dir = join(import.meta.dir, "..", ".build", "linkcatcher");
const app = join(dir, "LinkCatcher.app");
const opened = join(dir, "opened.txt");
// Launch Services keeps a catcher that a killed run left registered, and it handed another checkout's catcher this one's link, so each checkout has a scheme of its own.
export const linkScheme = "hushverify-" + Bun.hash(import.meta.dir).toString(16).slice(0, 6);

const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.hla.hush.verify.linkcatcher.${linkScheme}</string>
<key>CFBundleName</key><string>LinkCatcher</string>
<key>CFBundleExecutable</key><string>LinkCatcher</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Hush verify link</string>
<key>CFBundleURLSchemes</key><array><string>${linkScheme}</string></array></dict></array>
</dict></plist>`;

// The name line of the app in front. The user switches apps during a run, so a check names the app that must not be there.
export const frontApp = () =>
  Bun.spawnSync(["/bin/sh", "-c", "lsappinfo info -only name $(lsappinfo front)"]).stdout.toString().split("\n")[0].trim();

// Builds LinkCatcher when its source or its scheme changed, registers it for this checkout's links, and clears what it caught before.
export function catchLinks() {
  const binary = join(app, "Contents", "MacOS", "LinkCatcher");
  const info = join(app, "Contents", "Info.plist");
  const stale = !existsSync(info) || readFileSync(info, "utf8") !== plist;
  if (stale || !existsSync(binary) || statSync(binary).mtimeMs < statSync(source).mtimeMs) {
    mkdirSync(join(app, "Contents", "MacOS"), { recursive: true });
    writeFileSync(info, plist);
    const built = Bun.spawnSync(["swiftc", "-O", "-o", binary, source]);
    if (built.exitCode !== 0) throw new Error(`LinkCatcher didn't build: ${built.stderr}`);
    Bun.spawnSync(["codesign", "-s", "-", "--force", app]);
  }
  rmSync(opened, { force: true });
  Bun.spawnSync([lsregister, "-f", app]);
  return {
    opened: (): string[] => (existsSync(opened) ? readFileSync(opened, "utf8").trim().split("\n") : []),
    stop: () => Bun.spawnSync([lsregister, "-u", app]),
  };
}
