// A page's element names stand in for members of document and of a form, so Hush's page scripts reach each member through its prototype.
enum PageDOM {
    static let script = """
        const dom = (() => {
          // A page can replace Object's own functions later, so these are taken as the script starts.
          const { getPrototypeOf, getOwnPropertyDescriptor } = Object, known = new Map();
          const member = (node, name) => {
            const start = getPrototypeOf(node);
            let members = known.get(start);
            if (!members) known.set(start, members = { __proto__: null });
            if (!(name in members)) {
              let found;
              for (let proto = start; proto && !found; proto = getPrototypeOf(proto)) found = getOwnPropertyDescriptor(proto, name);
              members[name] = found;
            }
            return members[name];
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
    static func own(_ name: String) -> String { "({}.hasOwnProperty.call(globalThis, \"\(name)\") ? globalThis.\(name) : undefined)" }
}
