import AppKit

// Krenaktron fork: scripts kept in a folder of their own, run on the folder shown and the
// selection. The list follows the folder's own tree, each level indented.

extension AppSettings {
    /// Where the scripts live. /Users/Shared: every account on this Mac sees the same ones, and it
    /// is outside the folders macOS asks permission for (Desktop, Documents, Downloads).
    static let defaultScriptsFolder = "/Users/Shared/rustyfiles/Scripts"

    static var scriptsFolder: String {
        get {
            let s = UserDefaults.standard.string(forKey: "scriptsFolder") ?? ""
            return s.isEmpty ? defaultScriptsFolder : s
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "scriptsFolder")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "scriptsFolder"])
        }
    }
}

@MainActor
enum Scripts {
    /// What counts as a script: these extensions, or any file marked executable.
    static let extensions: Set<String> = ["sh", "zsh", "bash", "command", "py", "rb", "pl", "applescript", "scpt", "js"]

    static var folder: URL { URL(fileURLWithPath: (AppSettings.scriptsFolder as NSString).expandingTildeInPath, isDirectory: true) }

    struct Node {
        let url: URL
        let depth: Int
        let isFolder: Bool
        var name: String { isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent }
    }

    /// The tree, folders before scripts at each level, both by name as Finder sorts them.
    /// The first time, the folder is made with the sample scripts in it.
    static func tree() -> [Node] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) { installSamples() }
        var out: [Node] = []
        func walk(_ dir: URL, _ depth: Int) {
            guard depth < 12,
                let names = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isExecutableKey], options: [.skipsHiddenFiles])
            else { return }
            let sorted = names.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let dirs = sorted.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.pathExtension != "app" }
            for d in dirs {
                out.append(Node(url: d, depth: depth, isFolder: true))
                walk(d, depth + 1)
            }
            for f in sorted where !dirs.contains(f) && isScript(f) { out.append(Node(url: f, depth: depth, isFolder: false)) }
        }
        walk(folder, 0)
        return out
    }

    static func isScript(_ u: URL) -> Bool {
        if extensions.contains(u.pathExtension.lowercased()) { return true }
        return u.pathExtension.isEmpty && ((try? u.resourceValues(forKeys: [.isExecutableKey]).isExecutable) ?? false)
    }

    /// The scripts as menu items, indented by their folder's depth; a folder is a heading.
    static func fill(_ b: MenuBuilder, folder here: URL?, selection: [URL], run: @escaping (URL) -> Void, open: @escaping (URL) -> Void) {
        let nodes = tree()
        if nodes.allSatisfy(\.isFolder) {
            b.add(String(localized: "No scripts yet"), enabled: false) {}
        }
        for n in nodes {
            if n.isFolder {
                let i = NSMenuItem(title: n.name, action: nil, keyEquivalent: "")
                i.image = Icons.menu("folder")
                i.attributedTitle = NSAttributedString(string: n.name, attributes: [.font: NSFont.menuFont(ofSize: 0).withWeight(.semibold)])
                i.indentationLevel = min(n.depth, 15)
                b.menu.addItem(i)
            } else {
                let i = b.add(n.name, "scroll-text") { run(n.url) }
                i.indentationLevel = min(n.depth, 15)
                i.toolTip = description(of: n.url)
            }
        }
        b.separator()
        b.add(String(localized: "Open scripts folder"), "folder-open") { open(Scripts.folder) }
        b.add(String(localized: "Restore sample scripts"), "rotate-ccw") { installSamples() }
    }

    /// A script's "# Description:" line, shown as its tooltip.
    static func description(of u: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        let head = String(decoding: h.readData(ofLength: 2048), as: UTF8.self)
        for line in head.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            for p in ["# Description:", "# Descrição:", "-- Description:", "// Description:"] where t.hasPrefix(p) {
                return t.dropFirst(p.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: running

    struct Outcome: Sendable {
        let status: Int32
        let output: String
    }

    /// The program that runs `script`: its own first line (#!) when it is executable, else by
    /// its extension.
    nonisolated static func command(for script: URL) -> (String, [String]) {
        let p = script.path
        switch script.pathExtension.lowercased() {
        case "py": return ("/usr/bin/env", ["python3", p])
        case "rb": return ("/usr/bin/ruby", [p])
        case "pl": return ("/usr/bin/perl", [p])
        case "applescript", "scpt": return ("/usr/bin/osascript", [p])
        case "js": return ("/usr/bin/osascript", ["-l", "JavaScript", p])
        case "bash", "sh": return ("/bin/bash", [p])
        case "zsh", "command": return ("/bin/zsh", [p])
        default: return (p, [])
        }
    }

    /// Runs `script` in `folder` (its working folder) with the selection as arguments, and in
    /// RF_FOLDER and RF_SELECTION (one path a line). Output and errors come back together.
    nonisolated static func run(_ script: URL, folder: URL?, selection: [URL]) throws -> Outcome {
        let (program, args) = command(for: script)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = args + selection.map(\.path)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let here = folder.flatMap { $0.isFileURL ? $0 : nil } ?? home
        p.currentDirectoryURL = here
        var env = ProcessInfo.processInfo.environment
        env["RF_FOLDER"] = here.path
        env["RF_SELECTION"] = selection.map(\.path).joined(separator: "\n")
        env["RF_SCRIPTS"] = script.deletingLastPathComponent().path
        // an app started from the Dock has a short PATH: the usual places for tools are added
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".cargo/bin").path]
        env["PATH"] = (extra + [(env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")]).joined(separator: ":")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Outcome(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// What a script printed, in a window of its own; an error says so.
    static func report(_ script: URL, _ o: Outcome, in window: NSWindow?) {
        let text = o.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.status != 0 || !text.isEmpty else { return }
        let a = NSAlert()
        a.alertStyle = o.status == 0 ? .informational : .warning
        let name = script.deletingPathExtension().lastPathComponent
        a.messageText = o.status == 0 ? name : String(localized: "“\(name)” stopped with an error (\(o.status))")
        // the last part of a long output, where an error usually is
        a.informativeText = text.count > 3000 ? "…" + String(text.suffix(3000)) : text
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    // MARK: samples

    /// Writes the sample scripts that are missing (never over one that is there).
    static func installSamples() {
        let fm = FileManager.default
        for (path, body) in samples {
            let u = folder.appendingPathComponent(path)
            guard !fm.fileExists(atPath: u.path) else { continue }
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: u.path, contents: Data(body.utf8)) else { continue }
            if u.pathExtension == "sh" { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        }
    }

    /// The samples: each only makes new folders and files, never moves or replaces one.
    static let samples: [(String, String)] = [
        ("LEIA-ME.txt", """
        Scripts do rustyfiles
        =====================

        Cada arquivo desta pasta (e das subpastas) que termine em .sh, .zsh, .command, .py, .rb, .pl,
        .applescript ou .js aparece no botão Scripts e no menu do botão direito, na mesma árvore
        de pastas.

        Quando um script roda:
        - a pasta de trabalho é a pasta aberta no rustyfiles;
        - os itens selecionados chegam como argumentos ("$@" no shell);
        - RF_FOLDER tem a pasta aberta, RF_SELECTION os itens selecionados (um por linha) e
          RF_SCRIPTS a pasta do próprio script.

        Uma linha "# Descrição: ..." no começo vira a dica do script no menu.
        O que o script imprime aparece numa janela ao terminar. A pasta é recarregada depois.

        "Restaurar scripts de exemplo" só recria os exemplos que faltarem; não mexe nos seus.

        """),
        ("Criar estrutura/Projeto de design.sh", """
        #!/bin/bash
        # Descrição: cria as pastas de um projeto de design na pasta aberta
        set -e
        mkdir -p "01 Briefing" "02 Referências" "03 Trabalho/Fontes" "03 Trabalho/Imagens" "04 Exportações" "05 Entregue"

        """),
        ("Criar estrutura/Projeto de motion (After Effects).sh", """
        #!/bin/bash
        # Descrição: pergunta cliente e projeto e cria AAAAMMDD_CLIENTE_PROJETO com a estrutura de motion design (After Effects, Premiere, 3D)
        set -e
        ask() { osascript -e "text returned of (display dialog \\"$1\\" default answer \\"$2\\" with title \\"Projeto de motion\\")" 2>/dev/null; }
        client="$(ask "Cliente:" "CLIENTE")" || exit 0
        project="$(ask "Nome do projeto:" "PROJETO")" || exit 0
        [ -n "$client" ] && [ -n "$project" ] || exit 0
        root="$(date +%Y%m%d)_${client}_${project}"
        [ -e "$root" ] && { echo "Já existe: $root"; exit 1; }
        today="$(date +%Y-%m-%d)"
        mkdir -p "$root" && cd "$root"
        mkdir -p 01_ADMIN_DOCS/{Brief,Schedule,Budget_Contracts,Script_Storyboard}
        mkdir -p 02_REFERENCES/{Moodboard,Styleframes_LookDev,Motion_Timing}
        mkdir -p 03_ASSETS/{01_CLIENT_PROVIDED,02_VECTOR_AI,03_RASTER_PSD,04_3D_RENDERS,05_FOOTAGE_STOCK,07_FONTS}
        mkdir -p 03_ASSETS/06_AUDIO/{VO_Voiceover,Music,SFX}
        mkdir -p 04_PROJECT_FILES/01_AFTER_EFFECTS/_AUTOSAVE 04_PROJECT_FILES/{02_PREMIERE,03_ILLUSTRATOR,04_3D}
        mkdir -p 05_PRE_RENDERS "06_WIP_RENDERS/${today}_v01"
        mkdir -p 07_FINAL_DELIVERABLES/{Master_ProRes,H264_Web,Clean_Textless}
        note() { printf '%s\n' "$2" > "$1/_LEIA-ME.txt"; }
        note 03_ASSETS/01_CLIENT_PROVIDED "Manual da marca, logos e arquivos brutos do cliente."
        note 03_ASSETS/02_VECTOR_AI "Arquivos do Illustrator limpos, prontos para o After Effects."
        note 03_ASSETS/03_RASTER_PSD "Arquivos do Photoshop em camadas, texturas e imagens."
        note 03_ASSETS/04_3D_RENDERS "Sequências EXR/PNG do Cinema 4D, Blender etc."
        note 03_ASSETS/05_FOOTAGE_STOCK "Vídeos brutos e de banco de imagens."
        note 03_ASSETS/07_FONTS "Fontes do projeto: essenciais para arquivar e entregar."
        note 04_PROJECT_FILES/01_AFTER_EFFECTS/_AUTOSAVE "Aponte o Auto-Save do After Effects para esta pasta."
        note 04_PROJECT_FILES/02_PREMIERE "Montagem, edição ou mixagem final de áudio."
        note 04_PROJECT_FILES/03_ILLUSTRATOR "Vetores de trabalho e rascunhos."
        note 04_PROJECT_FILES/04_3D "Cenas 3D de trabalho."
        note 05_PRE_RENDERS "Renders intermediários, pré-composições pesadas, proxies."
        note 06_WIP_RENDERS "Versões para revisão do cliente (uma pasta por data e versão)."
        note 07_FINAL_DELIVERABLES "Masters aprovados, prontos para entrega."
        note 07_FINAL_DELIVERABLES/Master_ProRes "ProRes 422 HQ/4444 ou sem compressão."
        note 07_FINAL_DELIVERABLES/H264_Web "Entregas comprimidas (16x9, 9x16, 1x1)."
        note 07_FINAL_DELIVERABLES/Clean_Textless "Versões sem texto / com trilhas separadas."
        echo "Criado: $root"

        """),
        ("Criar estrutura/Pasta com a data de hoje.sh", """
        #!/bin/bash
        # Descrição: cria uma pasta com a data de hoje (2026-12-13), ou "2026-12-13 2" se já existir
        set -e
        base="$(date +%Y-%m-%d)"; name="$base"; n=2
        while [ -e "$name" ]; do name="$base $n"; n=$((n+1)); done
        mkdir "$name"

        """),
        ("Criar estrutura/Fotografia/Ensaio fotográfico.sh", """
        #!/bin/bash
        # Descrição: cria as pastas de um ensaio (RAW, seleção, tratadas, exportadas)
        set -e
        mkdir -p "RAW" "Seleção" "Tratadas" "Exportadas/Web" "Exportadas/Impressão"

        """),
        ("Criar estrutura/Fotografia/Pasta por arquivo selecionado.sh", """
        #!/bin/bash
        # Descrição: para cada arquivo selecionado, cria uma pasta vazia com o nome dele (sem extensão)
        set -e
        [ "$#" -gt 0 ] || { echo "Selecione um ou mais arquivos."; exit 1; }
        for f in "$@"; do
          d="$(dirname "$f")/$(basename "${f%.*}")"
          [ -e "$d" ] || mkdir "$d"
        done

        """),
        ("Imagens/Cópias em JPG.sh", """
        #!/bin/bash
        # Descrição: faz cópias JPG das imagens selecionadas (PSD, PNG, TIFF, HEIC…) na subpasta JPG
        [ "$#" -gt 0 ] || { echo "Selecione uma ou mais imagens."; exit 1; }
        made=0
        for f in "$@"; do
          [ -f "$f" ] || continue
          out="$(dirname "$f")/JPG"; mkdir -p "$out"
          dest="$out/$(basename "${f%.*}").jpg"
          [ -e "$dest" ] && continue
          sips -s format jpeg -s formatOptions 90 "$f" --out "$dest" >/dev/null 2>&1 && made=$((made+1))
        done
        echo "$made cópia(s) em JPG."

        """),
        ("Imagens/Cópias com 1920 px.sh", """
        #!/bin/bash
        # Descrição: faz cópias das imagens selecionadas com o lado maior em 1920 px, na subpasta 1920px
        [ "$#" -gt 0 ] || { echo "Selecione uma ou mais imagens."; exit 1; }
        made=0
        for f in "$@"; do
          [ -f "$f" ] || continue
          out="$(dirname "$f")/1920px"; mkdir -p "$out"
          dest="$out/$(basename "$f")"
          [ -e "$dest" ] && continue
          sips -Z 1920 "$f" --out "$dest" >/dev/null 2>&1 && made=$((made+1))
        done
        echo "$made cópia(s) com 1920 px."

        """),
        ("Listas/Lista de arquivos da pasta.sh", """
        #!/bin/bash
        # Descrição: grava um TXT com todos os arquivos da pasta aberta e das subpastas
        set -e
        out="Lista de arquivos $(date +%Y-%m-%d_%H%M%S).txt"
        find . -type f ! -name '.*' ! -name "$out" | sed 's|^\\./||' | sort > "$out"
        echo "$(wc -l < "$out" | tr -d ' ') arquivo(s) listados em “$out”."

        """),
        ("Listas/Copiar nomes da seleção.sh", """
        #!/bin/bash
        # Descrição: copia os nomes dos itens selecionados, um por linha
        [ "$#" -gt 0 ] || { echo "Selecione um ou mais itens."; exit 1; }
        for f in "$@"; do basename "$f"; done | pbcopy

        """),
    ]
}

extension NSFont {
    fileprivate func withWeight(_ w: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: pointSize, weight: w)
    }
}

// MARK: - the settings backup's files

/// Krenaktron fork: Settings › Export keeps the preferences; these are kept in files, so they
/// go in the same .plist under keys of their own: the bookmarks bar, the Dock icon chosen and
/// the scripts (each up to 1 MB, 20 MB in all).
@MainActor
enum BackupFiles {
    static let prefix = "rf.backup."

    static func collect() -> [String: Any] {
        var out: [String: Any] = [:]
        if let b = Bookmarks.fileData { out[prefix + "bookmarks"] = b }
        if let i = AppIcon.customData { out[prefix + "appIcon"] = i }
        var scripts: [String: Data] = [:]
        var total = 0
        let root = Scripts.folder.standardizedFileURL.path
        if let walk = FileManager.default.enumerator(at: Scripts.folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let u as URL in walk {
                let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard v?.isRegularFile == true, let size = v?.fileSize, size <= 1 << 20, total + size <= 20 << 20,
                    let data = try? Data(contentsOf: u) else { continue }
                let rel = String(u.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !rel.isEmpty else { continue }
                scripts[rel] = data
                total += size
            }
        }
        if !scripts.isEmpty {
            out[prefix + "scripts"] = scripts
            out[prefix + "scriptsFolder"] = AppSettings.scriptsFolder
        }
        return out
    }

    /// Puts them back. Bookmarks and the icon are replaced, as the settings are; a script is
    /// written only where there is none of that name (never over one).
    static func restore(_ dict: [String: Any]) {
        if let b = dict[prefix + "bookmarks"] as? Data, let list = try? JSONDecoder().decode([Bookmark].self, from: b) {
            Bookmarks.update { $0 = list }
        }
        if let i = dict[prefix + "appIcon"] as? Data { AppIcon.restore(i) }
        if let scripts = dict[prefix + "scripts"] as? [String: Data] {
            let fm = FileManager.default
            for (rel, data) in scripts where !rel.contains("..") {
                let u = Scripts.folder.appendingPathComponent(rel)
                guard !fm.fileExists(atPath: u.path) else { continue }
                try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.createFile(atPath: u.path, contents: data), Scripts.isScript(u) || u.pathExtension == "sh" {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
                }
            }
        }
    }
}
