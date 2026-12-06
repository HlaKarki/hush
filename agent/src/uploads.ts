import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve, sep } from "node:path";

// execute code already runs with the user's file access, so this only stops a page talking an agent into uploading a file
// from somewhere else.
export function uploadFolders(tasksRoots: string[], home = homedir()): string[] {
  return [join(home, "Downloads"), join(home, "Desktop"), join(home, "Documents"), ...tasksRoots].map(real);
}

export function outsideFolders(files: string[], folders: string[]): string | undefined {
  return files.find(file => {
    const path = real(file);
    return !folders.some(folder => path === folder || path.startsWith(folder + sep));
  });
}

export function uploadRefusal(path: string): string {
  return `path_not_allowed: ${path} is outside ~/Downloads, ~/Desktop, ~/Documents and Hush's task folders`;
}

// A file that doesn't exist yet can't be uploaded anyway, so resolving its .. parts is enough.
function real(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    return resolve(path);
  }
}
