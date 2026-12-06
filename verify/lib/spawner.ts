// Bun kills every process a file's tests spawned once one test times out but never a Worker's, so each instance starts here and a timeout fails only its test.
type Start = { id: number; argv: string[]; env: Record<string, string | undefined> };
type Kill = { kill: number; signal: number };
type Started = { id: number; pid: number } | { id: number; error: string } | { id: number; exited: number; exitCode: number | null; signalCode: string | null };

export type Instance = {
  readonly pid: number;
  readonly exitCode: number | null;
  readonly signalCode: string | null;
  readonly exited: Promise<number>;
  kill(signal: number): void;
};

let worker: Worker | undefined;
let starts = 0;
const waiting = new Map<number, { resolve(instance: Instance): void; reject(error: Error): void; late: Timer }>();
const running = new Map<number, { pid: number; gone: number; state: { exitCode: number | null; signalCode: string | null }; done(exited: number): void }>();
let watch: Timer | undefined;
// A pid that never comes would hold the loop with nothing to end the wait, so a start fails once its pid is this late.
const pidWait = 10000;

// A Worker that stays ref'd keeps the test process alive once its files end, so it holds the loop only while an instance starts or runs, as a child process would.
function idle() {
  if (running.size === 0) {
    clearInterval(watch);
    watch = undefined;
  }
  if (waiting.size === 0 && running.size === 0) (worker as Worker & { unref(): void } | undefined)?.unref();
}

function end(id: number, exitCode: number | null, signalCode: string | null, exited: number) {
  const instance = running.get(id);
  if (!instance) return;
  running.delete(id);
  instance.state.exitCode = exitCode;
  instance.state.signalCode = signalCode;
  idle();
  instance.done(exited);
}

// The Worker reaps each process it starts, so a pid that kill can't reach has ended, and an exit message still missing a second later was lost.
function check() {
  const now = performance.now();
  for (const [id, instance] of running) {
    try {
      process.kill(instance.pid, 0);
      continue;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ESRCH") continue;
    }
    instance.gone ||= now;
    if (now - instance.gone >= 1000) end(id, null, "no exit message", -1);
  }
}

function handle(message: Started) {
  if ("exited" in message) return end(message.id, message.exitCode, message.signalCode, message.exited);
  const asked = waiting.get(message.id);
  if (!asked) return;
  waiting.delete(message.id);
  clearTimeout(asked.late);
  if ("error" in message) {
    idle();
    return asked.reject(new Error(message.error));
  }
  const state = { exitCode: null as number | null, signalCode: null as string | null };
  let done!: (exited: number) => void;
  const exited = new Promise<number>(resolve => (done = resolve));
  running.set(message.id, { pid: message.pid, gone: 0, state, done });
  watch ??= setInterval(check, 250);
  (watch as Timer & { unref(): void }).unref();
  const id = message.id;
  asked.resolve({
    pid: message.pid,
    get exitCode() { return state.exitCode; },
    get signalCode() { return state.signalCode; },
    exited,
    // The Worker holds the process and knows whether it was reaped, so a signal never reaches a pid that a new process took.
    kill: signal => worker!.postMessage({ kill: id, signal } satisfies Kill),
  });
}

function spawner(): Worker {
  if (worker) return worker;
  worker = new Worker(new URL(import.meta.url).href);
  // Bun's expect().rejects waits in a nested loop that hears no more Worker messages once it starts inside one's handler, so each message is handled on a turn of its own.
  worker.onmessage = (event: MessageEvent<Started>) => void setImmediate(handle, event.data);
  return worker;
}

export function start(argv: string[], env: Record<string, string | undefined>): Promise<Instance> {
  const id = ++starts;
  const spawn = spawner() as Worker & { ref(): void };
  return new Promise((resolve, reject) => {
    const late = setTimeout(() => {
      waiting.delete(id);
      // The Worker can still start it, so the kill keeps it from running unseen.
      spawn.postMessage({ kill: id, signal: 9 } satisfies Kill);
      idle();
      reject(new Error(`the spawner gave no pid in ${pidWait / 1000} s`));
    }, pidWait);
    waiting.set(id, { resolve, reject, late });
    spawn.ref();
    spawn.postMessage({ id, argv, env } satisfies Start);
  });
}

if (!Bun.isMainThread) {
  const procs = new Map<number, ReturnType<typeof Bun.spawn>>();
  self.onmessage = (event: MessageEvent<Start | Kill>) => {
    const message = event.data;
    if ("kill" in message) return void procs.get(message.kill)?.kill(message.signal);
    try {
      const proc = Bun.spawn(message.argv, { stdout: "ignore", stderr: "ignore", env: message.env });
      procs.set(message.id, proc);
      postMessage({ id: message.id, pid: proc.pid } satisfies Started);
      proc.exited.then(exited => {
        procs.delete(message.id);
        postMessage({ id: message.id, exited, exitCode: proc.exitCode, signalCode: proc.signalCode } satisfies Started);
      });
    } catch (error) {
      postMessage({ id: message.id, error: String(error) } satisfies Started);
    }
  };
}
