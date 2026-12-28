// An element a page names after a member of document or of its form takes that member's place in every script world, so Hush's page scripts
// reach each member through its prototype. `scripts/check` fails on one that doesn't.
enum PageDOM {
    static let script = """
        const dom = (() => {
          const known = new Map();
          const member = (node, name) => {
            const start = Object.getPrototypeOf(node);
            let members = known.get(start);
            if (!members) known.set(start, members = new Map());
            if (!members.has(name)) {
              let found;
              for (let proto = start; proto && !found; proto = Object.getPrototypeOf(proto)) found = Object.getOwnPropertyDescriptor(proto, name);
              members.set(name, found);
            }
            return members.get(name);
          };
          return {
            get(node, name) {
              if (node === null || node === undefined) return undefined;
              const found = member(node, name);
              return found?.get ? found.get.call(node) : found?.value;
            },
            set(node, name, value) { member(node, name).set.call(node, value); },
            call(node, name, ...args) { return member(node, name).value.call(node, ...args); },
          };
        })();
        """

    // An element's id or a frame's name shows up as a global Hush never set, so a read of Hush's own global asks for one the window itself holds.
    static func own(_ name: String) -> String { "(Object.hasOwn(globalThis, \"\(name)\") ? globalThis.\(name) : undefined)" }
}
