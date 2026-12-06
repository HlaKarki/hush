// Sidebar geometry from debug.state, in window points from the top left like click and drag take.
export type Frame = { x: number; y: number; w: number; h: number };

export const center = (f: Frame): [number, number] => [f.x + f.w / 2, f.y + f.h / 2];

export function row(state: any, id: string): { id: string; frame: Frame; close: Frame; closeShown: boolean; slash: boolean; home: Frame | null } {
  const found = state.sidebar.rows.find((r: any) => r.id === id);
  if (!found) throw new Error(`no sidebar row for tab ${id}`);
  return found;
}

export const ids = (tabs: any[]) => tabs.map(t => t.id);
