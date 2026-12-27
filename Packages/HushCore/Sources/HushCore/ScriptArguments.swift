import Foundation

// What a script host runs. The host itself, like bun or zsh, says nothing about who connects.
public enum Script: Equatable, Hashable, Sendable {
    case agent
    case file(String)
    case module(String, folder: String)
    case inline

    public var name: String? {
        switch self {
        case .agent, .inline: nil
        case .file(let path): ProgramName.clean((path as NSString).lastPathComponent)
        case .module(let name, _): ProgramName.clean(name)
        }
    }

    public var folder: String? {
        switch self {
        case .agent, .inline: nil
        case .file(let path): (path as NSString).deletingLastPathComponent
        case .module(_, let folder): folder
        }
    }
}

// A program that runs other people's code, with the flags of its command line that hide where the script is.
public struct ScriptHost: Equatable, Sendable {
    public let name: String
    // Flags whose value is the next argument.
    public let valueFlags: Set<String>
    public let inlineFlags: Set<String>
    // Letters that take the rest of their own argument as a value, like perl's -MData::Dumper.
    public let attachedLetters: Set<Character>
    // Letters that take only the digits after them, like perl's -0777, so the letters that follow are flags again.
    public let numberLetters: Set<Character>
    // Words that come before the script, and words that run something other than a script file.
    let commands: Set<String>
    let inlineWords: Set<String>
    let moduleFlag: String?
    let signers: [Signer]

    init(_ name: String, _ signers: [Signer], values: String = "", inline: String = "", attached: String = "", numbers: String = "",
         commands: String = "", inlineWords: String = "", module: String? = nil) {
        func words(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }
        self.name = name
        self.signers = signers
        valueFlags = words(values)
        inlineFlags = words(inline)
        attachedLetters = Set(attached)
        numberLetters = Set(numbers)
        self.commands = words(commands)
        self.inlineWords = words(inlineWords)
        moduleFlag = module
    }

    // Anyone can sign ad hoc, so an interpreter built that way, like Homebrew's node, is a program of its own.
    public static let all: [ScriptHost] = [
        ScriptHost("bun", [.team(identifier: "bun", team: "7FRXF46ZSN")],
                   values: """
                   -r --preload --require --import --cwd --env-file --port --tsconfig-override -F --filter --elide-lines --shell --watch-kill-signal
                   --cpu-prof-name --cpu-prof-dir --cpu-prof-interval --heap-prof-name --heap-prof-dir --heap-prof-interval --install --conditions
                   --fetch-preconnect --max-http-header-size --dns-result-order --redirect-warnings --disable-warning --title --unhandled-rejections
                   --console-depth --user-agent --cron-title --cron-period --main-fields --extension-order -d --define --drop --feature -l --loader
                   --jsx-factory --jsx-fragment --jsx-import-source --jsx-runtime --timeout --rerun-each --retry --seed --coverage-reporter
                   --coverage-dir -t --test-name-pattern --reporter --reporter-outfile --max-concurrency --path-ignore-patterns --parallel-delay --shard
                   """,
                   inline: "-e --eval -p --print --timings", commands: "run test",
                   inlineWords: "x exec repl create c init install i ci add a update remove rm link publish patch pm build"),
        ScriptHost("node", [.team(identifier: "node", team: "HX7739G8FX")],
                   values: """
                   -r --require --import --loader --experimental-loader --env-file --env-file-if-exists -C --conditions --title --input-type
                   --disable-proto --disable-warning --dns-result-order --unhandled-rejections --redirect-warnings --diagnostic-dir --icu-data-dir
                   --openssl-config --tls-cipher-list --tls-keylog --localstorage-file --snapshot-blob --build-snapshot-config
                   --experimental-config-file --experimental-package-map --experimental-sea-config --trace-event-categories
                   --trace-event-file-pattern --trace-require-module --cpu-prof-dir --cpu-prof-name --cpu-prof-interval --heap-prof-dir
                   --heap-prof-name --heap-prof-interval --heapsnapshot-signal --heapsnapshot-near-heap-limit --report-dir --report-directory
                   --report-filename --report-signal --inspect-port --debug-port --inspect-publish-uid --watch-path --watch-kill-signal
                   --allow-fs-read --allow-fs-write --max-http-header-size --network-family-autoselection-attempt-timeout --secure-heap
                   --secure-heap-min --stack-trace-limit --max-old-space-size-percentage --v8-pool-size --use-largepages --security-revert
                   --security-reverts --test-concurrency --test-coverage-branches --test-coverage-exclude --test-coverage-functions
                   --test-coverage-include --test-coverage-lines --test-global-setup --test-isolation --experimental-test-isolation
                   --experimental-test-tag-filter --test-name-pattern --test-random-seed --test-reporter --test-reporter-destination
                   --test-rerun-failures --test-shard --test-skip-pattern --test-timeout
                   """,
                   inline: "-e --eval -p --print --run --entry-url", inlineWords: "inspect"),
        ScriptHost("deno", [.team(identifier: "deno", team: "2H4KBF436B")],
                   values: """
                   -c --config --import-map -L --log-level --ext --node-modules-linker --lock --cert --min-dep-age --minimum-dependency-age
                   --inspect-publish-uid --location --seed --preload --require --conditions --cpu-prof-dir --cpu-prof-name --cpu-prof-interval --port
                   --host --filter --coverage-threshold --reporter --junit-path --retry --repeats --shard --related
                   """,
                   commands: "run watch serve test bench",
                   inlineWords: """
                   eval repl task x create init jupyter install i ci add remove update lint bundle compile desktop publish deploy sandbox
                   """),
        ScriptHost("python", [.team(identifier: "python3", team: "BMM5U3QVKW"), .team(identifier: "org.python.python", team: "BMM5U3QVKW"),
                              .apple(identifier: "com.apple.python3")],
                   values: "-W -X --check-hash-based-pycs", inline: "-c -i", module: "-m"),
        ScriptHost("ruby", [.apple(identifier: "com.apple.ruby")],
                   values: "-C -E -I -r --encoding --external-encoding --internal-encoding --enable --disable --dump", inline: "-e -K -S",
                   attached: "Fix", numbers: "0TW"),
        ScriptHost("perl", [.apple(identifier: "com.apple.perl"), .apple(identifier: "com.apple.perl5")],
                   values: "-I", inline: "-e -E -d -S", attached: "CDFMVimx", numbers: "0l"),
        ScriptHost("uv", [.team(identifier: "sh.astral.uv", team: "2DC432GLL2"), .team(identifier: "sh.astral.uvx", team: "2DC432GLL2")],
                   values: """
                   --extra --no-extra --group --no-group --only-group --no-editable-package --env-file -w --with --with-editable --with-requirements
                   --package --python-platform --index --default-index -i --index-url --extra-index-url -f --find-links --index-strategy
                   --keyring-provider -P --upgrade-package --upgrade-group --resolution --prerelease --prerelease-package --fork-strategy
                   --exclude-newer --exclude-newer-package --no-sources-package --reinstall-package --link-mode -C --config-setting
                   --config-settings-package --no-build-isolation-package --no-build-package --no-binary-package --cache-dir --refresh-package -p
                   --python --color --allow-insecure-host --directory --project --config-file
                   """,
                   inline: "--module", commands: "run", inlineWords: "tool sync pip add remove build init", module: "-m"),
        // The shells disagree on whether -O, -R and -T take a value, so each reads as inline.
        ScriptHost("shell", ["sh", "bash", "zsh", "dash", "ksh"].map { .apple(identifier: "com.apple.\($0)") },
                   values: "-o +o --rcfile --init-file --emulate", inline: "-c -s +c +s -O +O -R +R -T +T"),
        ScriptHost("csh", [.apple(identifier: "com.apple.csh")], inline: "-c -s"),
    ]

    public static let signers = all.flatMap(\.signers)

    public init?(signer: Signer) {
        guard let host = Self.all.first(where: { $0.signers.contains(signer) }) else { return nil }
        self = host
    }

    // Code with no file asks the user in every session, so a flag missing from the lists is skipped and never counts as inline.
    public func script(arguments: [String], folder: String, agent: String, resolve: (String) -> String?) -> Script {
        var rest = arguments.dropFirst()
        // bun reads its command from the first word even when that word is a flag's value, so a command word counts only there.
        let word = rest.firstIndex { !$0.hasPrefix("-") }
        if let word, inlineWords.contains(rest[word]) { return .inline }
        var command = false
        var flags = true
        while let argument = rest.popFirst() {
            if flags, argument == "--" { flags = false; continue }
            if flags, argument == "-" { return .inline }
            if flags, argument.count > 1, argument.hasPrefix("-") || (takesPlus && argument.hasPrefix("+")) {
                switch kind(of: argument) {
                case .plain: break
                case .value: rest = rest.dropFirst()
                case .inline: return .inline
                case .module(let attached):
                    guard let name = attached ?? rest.first else { return .inline }
                    return .module(name, folder: folder)
                }
                continue
            }
            if !command, commands.contains(argument) || inlineWords.contains(argument) {
                guard flags, commands.contains(argument), rest.startIndex - 1 == word else { return .inline }
                command = true
                continue
            }
            // deno and uv run an address like npm:cowsay or https://x.dev/a.py, so a file of that name is not what runs.
            if argument.prefix(while: { $0 != "/" }).contains(":") { return .inline }
            guard let file = resolve(argument.hasPrefix("/") ? argument : folder + "/" + argument) else { return .inline }
            return file == agent ? .agent : .file(file)
        }
        return .inline
    }

    private var takesPlus: Bool { valueFlags.contains("+o") }

    private enum Kind { case plain, value, inline, module(attached: String?) }

    private func kind(of argument: String) -> Kind {
        if valueFlags.contains(argument) { return .value }
        if argument.hasPrefix("--") {
            return inlineFlags.contains(String(argument.prefix { $0 != "=" })) ? .inline : .plain
        }
        var letters = argument.dropFirst()
        while let letter = letters.popFirst() {
            let flag = "\(argument.first!)\(letter)"
            if inlineFlags.contains(flag) { return .inline }
            if flag == moduleFlag { return .module(attached: letters.isEmpty ? nil : String(letters)) }
            if attachedLetters.contains(letter) { return .plain }
            if numberLetters.contains(letter) {
                let hex = letter == "0" && letters.first == "x"
                letters = letters.dropFirst(hex ? 1 : 0).drop { hex ? $0.isHexDigit : $0.isNumber }
                continue
            }
            // bash reads -oc as -o and -c, and zsh reads it as an option named c, so letters after a shell's o are inline.
            if valueFlags.contains(flag) { return letters.isEmpty ? .value : takesPlus ? .inline : .plain }
        }
        return .plain
    }

    public struct Launch: Equatable, Sendable {
        public let path: String
        public let arguments: [String]

        // The kernel's KERN_PROCARGS2 bytes: a count, the program's path, padding, the arguments, then the environment.
        public init?(bytes: [UInt8]) {
            let head = MemoryLayout<Int32>.size
            guard bytes.count > head else { return nil }
            let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
            var at = bytes[head...].firstIndex(of: 0) ?? bytes.count
            path = String(decoding: bytes[head..<at], as: UTF8.self)
            while at < bytes.count, bytes[at] == 0 { at += 1 }
            var found: [String] = []
            while found.count < count, at < bytes.count {
                let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
                found.append(String(decoding: bytes[at..<end], as: UTF8.self))
                at = end + 1
            }
            arguments = found
        }
    }
}
