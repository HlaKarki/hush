import { macprobe } from "./hush";
import { served } from "./speaker";

export type Proc = { pid: number; footprint: number; cpuNs: number; wakeups: number; kind: string };

// WebKit's helpers are launchd services and no child of Hush, so the tree takes each process's services too and counts each once.
export function processes(root: number): Proc[] {
  const rows = new Map<number, Omit<Proc, "kind">>();
  const fromLaunchd = new Set<number>();
  const take = (pid: number, service: boolean) => {
    const found: Omit<Proc, "kind">[] = [];
    for (const row of macprobe("usage", String(pid)) as Omit<Proc, "kind">[]) {
      if (rows.has(row.pid)) continue;
      rows.set(row.pid, row);
      if (service) fromLaunchd.add(row.pid);
      found.push(row);
    }
    return found;
  };
  const queue = take(root, false);
  for (let next = queue.shift(); next; next = queue.shift()) for (const pid of served(next.pid)) queue.push(...take(pid, true));
  const ps = Bun.spawnSync(["ps", "-o", "pid=,command=", "-p", [...rows.keys()].join(",")]).stdout.toString();
  const commands = new Map(ps.trim().split("\n").map(line => {
    const [, pid, command] = line.trim().match(/^(\d+)\s+(.*)$/) ?? [];
    return [Number(pid), command ?? ""] as const;
  }));
  return [...rows.values()].map(r => ({ ...r, kind: r.pid === root ? "browser" : kindOf(commands.get(r.pid) ?? "", fromLaunchd.has(r.pid)) }));
}

const webkitKinds: Record<string, string> = { WebContent: "renderer", GPU: "gpu", Networking: "network" };

function kindOf(command: string, service: boolean) {
  if (command.includes("--extension-process")) return "extension";
  const type = command.match(/--type=(\S+)/)?.[1];
  if (type === "gpu-process") return "gpu";
  if (type === "utility") return command.match(/--utility-sub-type=(\w+)\./)?.[1] ?? "utility";
  if (type || !service) return type ?? "other";
  // A service has no switches, so its file name says what it is, and one that isn't WebKit's keeps that name as its kind.
  const name = command.split("/").pop() ?? "";
  return webkitKinds[name.match(/^com\.apple\.WebKit\.(\w+)/)?.[1] ?? ""] ?? (name || "other");
}

export const mb = (bytes: number) => Math.round((bytes / 2 ** 20) * 10) / 10;

// The network and GPU processes read about 2 MB lower under a memory pressure warning, so each reading keeps macOS's level (1 normal, 2 warning, 4 critical).
export const pressure = () => Number(Bun.spawnSync(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).stdout.toString().trim());

export function footprint(procs: Proc[]) {
  const byKind: Record<string, number> = {};
  for (const p of procs) byKind[p.kind] = (byKind[p.kind] ?? 0) + p.footprint;
  const total = procs.reduce((sum, p) => sum + p.footprint, 0);
  return {
    totalMB: mb(total),
    processes: procs.length,
    pressure: pressure(),
    byKindMB: Object.fromEntries(Object.entries(byKind).sort().map(([kind, bytes]) => [kind, mb(bytes)])),
  };
}
