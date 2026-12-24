import Foundation
import TokenDietCore

/// The marked block in shell rc files. Works on bytes so everything outside it survives untouched.
enum RCBlock {
    static let begin = "# >>> token-diet >>>"
    static let end = "# <<< token-diet <<<"

    /// Removes complete blocks only. A lone begin or end marker is user content and stays.
    static func strip(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        while let block = find(bytes) {
            var start = block.lowerBound
            // Drop the separator `append` added, unless that would join two of the user's lines.
            if start > 0, bytes[start - 1] == 10 {
                if block.upperBound == bytes.count || bytes[..<(start - 1)].last == 10 { start -= 1 }
            }
            bytes.removeSubrange(start..<block.upperBound)
        }
        return Data(bytes)
    }

    static func append(_ block: String, to data: Data) -> Data {
        var result = data
        if !result.isEmpty { result.append(10) }
        result.append(Data(block.utf8))
        return result
    }

    private static func find(_ bytes: [UInt8]) -> Range<Int>? {
        var lineStart = 0
        var blockStart: Int?
        while lineStart < bytes.count {
            let newline = bytes[lineStart...].firstIndex(of: 10)
            let next = newline.map { $0 + 1 } ?? bytes.count
            var line = bytes[lineStart..<(newline ?? bytes.count)]
            if line.last == 13 { line = line.dropLast() }
            if line.elementsEqual(begin.utf8) {
                blockStart = lineStart
            } else if line.elementsEqual(end.utf8), let blockStart {
                return blockStart..<next
            }
            lineStart = next
        }
        return nil
    }
}

enum Shim {
    static let marker = "# token-diet shim"

    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func fishQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    private static func healthCheck(_ proxyBase: String, seconds: String, quoted: String) -> String {
        "/usr/bin/curl -fs -m \(seconds) --noproxy '*' \(quoted) >/dev/null 2>&1"
    }

    /// Point `name` at the proxy, remembering what the user had.
    private static func route(_ name: String, to url: String, proxyBase: String) -> String {
        """
        case "${\(name)-}" in \(quote(proxyBase))*) ;; '') unset TOKEN_DIET_ORIG_\(name) ;; *) export TOKEN_DIET_ORIG_\(name)="$\(name)" ;; esac
        export \(name)=\(quote(url))
        """
    }

    /// Undo `route` when the value still points at the proxy.
    private static func restore(_ name: String, proxyBase: String) -> String {
        """
        case "${\(name)-}" in \(quote(proxyBase))*) if [ -n "${TOKEN_DIET_ORIG_\(name)-}" ]; then export \(name)="$TOKEN_DIET_ORIG_\(name)"; else unset \(name); fi ;; esac
        """
    }

    // MARK: rc block

    static func rcBlock(fish: Bool, binDir: String, proxyBase: String, providers: [APIProvider]) -> String {
        let health = proxyBase + TokenDiet.healthPath
        let variables = providers.flatMap { provider in
            provider.baseURLVariables.map { ($0, proxyBase + provider.clientBaseSuffix) }
        }
        let body: [String]
        if fish {
            let pattern = fishQuote(proxyBase + "*")
            body = [
                "if test -d \(fishQuote(binDir)); and test \"$PATH[1]\" != \(fishQuote(binDir))",
                "    set -gx PATH \(fishQuote(binDir)) $PATH",
                "end",
                "if \(healthCheck(proxyBase, seconds: "0.3", quoted: fishQuote(health)))",
            ] + variables.map { name, url in
                """
                    if set -q \(name); and not string match -q -- \(pattern) "$\(name)"
                        set -gx TOKEN_DIET_ORIG_\(name) $\(name)
                    else if not set -q \(name)
                        set -e TOKEN_DIET_ORIG_\(name)
                    end
                    set -gx \(name) \(fishQuote(url))
                """
            } + ["else"] + variables.map { name, _ in
                """
                    if string match -q -- \(pattern) "$\(name)"
                        if set -q TOKEN_DIET_ORIG_\(name)
                            set -gx \(name) $TOKEN_DIET_ORIG_\(name)
                        else
                            set -e \(name)
                        end
                    end
                """
            } + ["end"]
        } else {
            body = [
                "if [ -d \(quote(binDir)) ]; then",
                "case \":$PATH:\" in \(quote(":" + binDir + ":"))*) ;; *) export PATH=\(quote(binDir))\":$PATH\" ;; esac",
                "fi",
                "if \(healthCheck(proxyBase, seconds: "0.3", quoted: quote(health))); then",
            ] + variables.map { route($0.0, to: $0.1, proxyBase: proxyBase) }
                + ["else"] + variables.map { restore($0.0, proxyBase: proxyBase) } + ["fi"]
        }
        return ([RCBlock.begin] + body + [RCBlock.end]).joined(separator: "\n") + "\n"
    }

    // MARK: PATH shim

    static func script(cli: CLIKind, real: String, binDir: String, proxyBase: String,
                       systemDirs: [String], routed: Bool) -> String {
        let name = cli.rawValue
        let base = proxyBase + TokenDiet.cliPathPrefix + name
        let anthropic = APIProvider.anthropic.baseURLVariables.map { ($0, base) }
        let openai = APIProvider.openai.baseURLVariables.map { ($0, base + "/v1") }
        let all = APIProvider.allCases.flatMap(\.baseURLVariables) + ["ANTHROPIC_API_BASE"]

        var targets: [(String, String)] = []
        if routed {
            switch cli {
            case .claude: targets = anthropic
            case .codex: targets = openai
            case .gemini: targets = APIProvider.gemini.baseURLVariables.map { ($0, base) }
            case .aider: targets = anthropic + [("ANTHROPIC_API_BASE", base)] + openai
            case .hermes, .opencode, .unknown: break
            }
        }

        let fallback = systemDirs.map { ":" + $0 }.joined()
        var lines = [
            "#!/bin/sh",
            marker + " (" + name + "). Generated; removed by uninstall.",
            "real=\(quote(real))",
            """
            if [ ! -x "$real" ]; then
              real=
              search=$PATH\(quote(fallback))
              old_ifs=$IFS; IFS=:; set -f
              for dir in $search; do
                candidate=$dir/\(name)
                [ -n "$dir" ] && [ -f "$candidate" ] && [ -x "$candidate" ] || continue
                [ "$dir" -ef \(quote(binDir)) ] && continue
                /usr/bin/head -c 64 "$candidate" | LC_ALL=C /usr/bin/grep -q '\(marker)' && continue
                real=$candidate; break
              done
              IFS=$old_ifs; set +f
              if [ -z "$real" ]; then echo 'token-diet: \(name) not found' >&2; exit 127; fi
            fi
            export X_TOKEN_DIET_CLI=\(name)
            """,
        ]
        let restoreAll = all.map { restore($0, proxyBase: proxyBase) }.joined(separator: "\n")
        if targets.isEmpty {
            // Not routable by hooks: undo anything the shell block exported.
            lines += [restoreAll]
        } else {
            lines.append("if \(healthCheck(proxyBase, seconds: "0.5", quoted: quote(proxyBase + TokenDiet.healthPath))); then")
            lines += targets.map { route($0.0, to: $0.1, proxyBase: proxyBase) }
            if cli == .claude { lines.append(claudeArguments(url: base)) }
            if cli == .codex {
                lines.append("""
                case "${1-}" in
                  queue|app|app-server|remote-control|update|login|logout|completion) ;;
                  *) set -- -c \(quote("openai_base_url=\"\(base)/v1\"")) "$@" ;;
                esac
                """)
            }
            lines += ["else", restoreAll, "fi"]
        }
        lines.append("exec \"$real\" \"$@\"")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Claude Code's settings.json env beats the process environment, so the URL must go in `--settings`.
    /// A user's own `--settings` is merged with plutil; if they set the base URL there, or it cannot be
    /// parsed, their arguments are left alone.
    private static func claudeArguments(url: String) -> String {
        let ours = "{\"env\":{\"ANTHROPIC_BASE_URL\":\"\(url)\"}}"
        return """
        td_merge() {
          file=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/token-diet.XXXXXX") || return 1
          inline=
          case "$(printf %s "$1" | /usr/bin/tr -d ' \\t\\r\\n')" in
            '{'*) inline=1; printf %s "$1" >"$file" ;;
            *) /bin/cat -- "$1" >"$file" 2>/dev/null || { /bin/rm -f "$file"; return 1; } ;;
          esac
          case "$(/usr/bin/tr -d ' \\t\\r\\n' <"$file")" in
            '{}') printf %s \(quote(ours)) >"$file" ;;
            '{'*)
              if /usr/bin/plutil -extract env.ANTHROPIC_BASE_URL raw -o - "$file" >/dev/null 2>&1; then /bin/rm -f "$file"; return 1; fi
              /usr/bin/plutil -insert env -json '{}' "$file" >/dev/null 2>&1
              /usr/bin/plutil -insert env.ANTHROPIC_BASE_URL -string \(quote(url)) "$file" >/dev/null 2>&1 || { /bin/rm -f "$file"; return 1; } ;;
            *) /bin/rm -f "$file"; return 1 ;;
          esac
          # A settings file may hold keys: keep it out of argv and pass the private copy instead.
          # ponytail: exec leaves that 0600 copy in the per-user TMPDIR until macOS prunes it.
          if [ -n "$inline" ]; then merged=$(/bin/cat "$file"); /bin/rm -f "$file"; else merged=$file; fi
        }
        case "${1-}" in
          update|upgrade|install) ;;
          *)
            count=$#; seen=; want=; literal=
            while [ "$count" -gt 0 ]; do
              arg=$1; shift; count=$((count - 1))
              if [ -n "$want" ]; then
                want=; if td_merge "$arg"; then arg=$merged; fi
              elif [ -z "$literal" ]; then
                case $arg in
                  --) literal=1 ;;
                  --settings) seen=1; want=1 ;;
                  --settings=*) seen=1; if td_merge "${arg#--settings=}"; then arg=--settings=$merged; fi ;;
                esac
              fi
              set -- "$@" "$arg"
            done
            [ -n "$seen" ] || set -- --settings \(quote(ours)) "$@" ;;
        esac
        """
    }
}
