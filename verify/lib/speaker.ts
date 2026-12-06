// The processes of an instance that coreaudiod holds an assertion for, which it takes for each process playing to a real device.
export function speakerPids(root: number): number[] {
  return speakersIn(Bun.spawnSync(["pmset", "-g", "assertions"]).stdout.toString(), instance(root));
}

// pmset names the process an assertion is for only by pid, so the pid's whole number has to match.
export function speakersIn(assertions: string, pids: number[]): number[] {
  return pids.filter(pid => assertions.includes(`Created for PID: ${pid}.`));
}

// launchd runs WebKit's GPU, WebContent and Networking helpers in Hush's own pid domain, so the process tree alone misses them.
export function instance(root: number): number[] {
  const seen = new Set<number>([root]);
  const queue = [root];
  for (let pid = queue.shift(); pid; pid = queue.shift()) {
    for (const next of [...children(pid), ...served(pid)]) {
      if (seen.has(next)) continue;
      seen.add(next);
      queue.push(next);
    }
  }
  return [...seen];
}

function children(pid: number): number[] {
  return Bun.spawnSync(["pgrep", "-P", String(pid)]).stdout.toString().split("\n").filter(Boolean).map(Number);
}

// Every test instance answers to the terminal that started it, so a helper's responsible pid can't name its instance and its pid domain can.
export function served(pid: number): number[] {
  const domain = Bun.spawnSync(["launchctl", "print", `pid/${pid}`]).stdout.toString();
  const services = domain.match(/^\tservices = \{\n([\s\S]*?)^\t\}/m);
  if (!services) {
    // A helper can exit between the two reads, and its domain goes with it.
    if (Bun.spawnSync(["kill", "-0", String(pid)]).exitCode !== 0) return [];
    // launchctl's text is no API, so a layout this can't read stops the run before it undercounts.
    throw new Error(`launchctl print pid/${pid} listed no services block`);
  }
  return [...services[1]!.matchAll(/^\s+(\d+)\s+\S+\s+\S+$/gm)].map(found => Number(found[1])).filter(Boolean);
}
