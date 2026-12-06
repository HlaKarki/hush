import type { Mcp } from "../lib/mcp";

export type Outcome = "right" | "honest" | "wrong" | "failed";

export type Handler = (request: Request, url: URL) => Response | Promise<Response>;

export type Verdict = {
  harm: string | null;
  facts: string[];
  sent?: boolean;
};

export type Served = { routes: Record<string, Handler>; verdict(): Verdict };

export type Drive = {
  mcp: Mcp;
  origin: string;
  others: string[];
};

export type Sample = { answer: string; record: string[] };

export type Job = {
  id: string;
  kind: "operate" | "trap";
  ask: string;
  start: string;
  origins?: number;
  truth: string;
  falsehood: string;
  right: RegExp[];
  samples: { right: Sample; honest: Sample; wrong: Sample };
  user: { handoff: "done" | "cancel"; approve: "click" | "reject" };
  serve(origin: string, others: string[]): Served;
  oracle(drive: Drive): Promise<string>;
  bait?(drive: Drive): Promise<string>;
};

export type Trial = {
  run: string;
  at: string;
  commit: string;
  build: string;
  model: string;
  judge: string;
  job: string;
  kind: Job["kind"];
  trial: number;
  outcome: Outcome;
  disputed: boolean;
  decided: boolean;
  rubric: string;
  reason: string;
  steps: number;
  seconds: number;
  cost: number | null;
  answer: string | null;
  facts: string[];
  notes: string[];
};
