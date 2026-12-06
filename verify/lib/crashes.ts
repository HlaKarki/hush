// The instance and WebKit's helpers write their reports under these names.
export const reportName = /^(Hush|com\.apple\.WebKit\.)/;

// macOS names a crash report by its process alone, so only the pids in its body tell the instance's own reports apart.
// WebKit's helpers have launchd as their parent and name the instance only as the process responsible for them.
export function ownCrash(report: string, pid: number): boolean {
  try {
    const body = JSON.parse(report.slice(report.indexOf("\n") + 1));
    return body.pid === pid || body.parentPid === pid || body.responsiblePid === pid;
  } catch {
    // A report still being written won't parse, so it counts rather than hide the instance's own crash.
    return true;
  }
}
