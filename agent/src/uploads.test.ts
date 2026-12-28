import { expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { outsideFolders, uploadFolders } from "./edge/uploads";

test("only files inside the user's folders or Hush's task folders may be uploaded", () => {
  const home = mkdtempSync(join(tmpdir(), "hush-uploads-"));
  for (const folder of ["Downloads", "Desktop", "Documents", ".ssh", "tasks/t1"]) mkdirSync(join(home, folder), { recursive: true });
  for (const file of ["Downloads/cv.pdf", ".ssh/id_ed25519", "tasks/t1/notes.txt", "tasks.json"]) writeFileSync(join(home, file), "x");
  symlinkSync(join(home, ".ssh/id_ed25519"), join(home, "Desktop/key"));
  const folders = uploadFolders([join(home, "tasks")], home);

  expect(outsideFolders([join(home, "Downloads/cv.pdf"), join(home, "tasks/t1/notes.txt")], folders)).toBeUndefined();
  expect(outsideFolders([join(home, "Downloads/cv.pdf"), join(home, ".ssh/id_ed25519")], folders)).toBe(join(home, ".ssh/id_ed25519"));
  expect(outsideFolders([join(home, "Downloads/../.ssh/id_ed25519")], folders)).toBe(join(home, "Downloads/../.ssh/id_ed25519"));
  expect(outsideFolders([join(home, "Desktop/key")], folders)).toBe(join(home, "Desktop/key"));
  expect(outsideFolders([join(home, "tasks.json")], folders)).toBe(join(home, "tasks.json"));
  expect(outsideFolders([join(home, "Downloadsx/cv.pdf")], folders)).toBe(join(home, "Downloadsx/cv.pdf"));
});
