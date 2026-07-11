import AppKit
import Foundation
import CoreGraphics
import ImageIO
import Vision

let version = "0.2.0"

// Line-buffer stdout so watch-mode output reaches log files immediately.
setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Options

struct Options {
    var dryRun = false
    var datePrefix = false
    var watch = false
    var maxLength = 40
    var languages = ["zh-Hant", "zh-Hans", "ja", "en-US"]
}

let usage = """
snapname \(version) — rename screenshots by what's in them (macOS Vision OCR)

USAGE:
  snapname [options] <file-or-folder> ...
  snapname --watch <folder>

OPTIONS:
  -n, --dry-run        Preview new names without renaming
  -d, --date           Prefix names with the file's creation date (yyyy-MM-dd)
  -w, --watch          Watch a folder and rename new screenshots automatically
  -m, --max-length N   Maximum name length (default: 40)
  -l, --lang codes     OCR languages, comma separated (default: zh-Hant,zh-Hans,ja,en-US)
  -h, --help           Show this help
      --version        Show version

EXAMPLES:
  snapname ~/Desktop/Screenshot.png
  snapname --dry-run ~/Desktop
  snapname --date --watch ~/Desktop
"""

var options = Options()
var inputPaths: [String] = []

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let arg = args.removeFirst()
    switch arg {
    case "-n", "--dry-run": options.dryRun = true
    case "-d", "--date": options.datePrefix = true
    case "-w", "--watch": options.watch = true
    case "-m", "--max-length":
        guard let value = args.first, let n = Int(value), n > 4 else {
            fail("--max-length needs a number greater than 4")
        }
        args.removeFirst()
        options.maxLength = n
    case "-l", "--lang":
        guard let value = args.first else { fail("--lang needs a comma-separated list of language codes") }
        args.removeFirst()
        options.languages = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--version":
        print(version)
        exit(0)
    default:
        if arg.hasPrefix("-") { fail("unknown option \(arg)\n\n\(usage)") }
        inputPaths.append(arg)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("snapname: " + message + "\n").utf8))
    exit(1)
}

guard !inputPaths.isEmpty else {
    print(usage)
    exit(1)
}

// MARK: - OCR

let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "bmp"]

struct Line {
    let text: String
    let box: CGRect
    let confidence: Float
}

func recognizeLines(in url: URL) throws -> [Line] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw NSError(domain: "snapname", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "cannot read image"])
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = options.languages
    if #available(macOS 13.0, *) {
        request.automaticallyDetectsLanguage = true
    }
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])
    return (request.results ?? []).compactMap { observation in
        guard let candidate = observation.topCandidates(1).first,
              candidate.confidence > 0.3 else { return nil }
        let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return Line(text: text, box: observation.boundingBox, confidence: candidate.confidence)
    }
}

// MARK: - Game rules

/// User-editable keyword rules: `~/.config/snapname/games.txt`, one game per line,
/// `名稱=關鍵字1,關鍵字2,...`. If any keyword appears in the OCR text, the game
/// name is used as the file name prefix.
struct GameRule {
    let name: String
    let keywords: [String]
}

let gameRules: [GameRule] = {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/snapname/games.txt")
    guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return content.split(separator: "\n").compactMap { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let equals = trimmed.firstIndex(of: "=") else { return nil }
        let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
        let keywords = trimmed[trimmed.index(after: equals)...]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !name.isEmpty, !keywords.isEmpty else { return nil }
        return GameRule(name: name, keywords: keywords)
    }
}()

func matchGame(in lines: [Line]) -> String? {
    guard !gameRules.isEmpty else { return nil }
    let allText = lines.map(\.text).joined(separator: " ")
    return gameRules.first { rule in
        rule.keywords.contains { allText.contains($0) }
    }?.name
}

// MARK: - Name generation

func sanitize(_ raw: String, maxLength: Int) -> String? {
    let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>#$&{}@=+`~")
        .union(.controlCharacters)
        .union(.illegalCharacters)
    var cleaned = raw.components(separatedBy: forbidden).joined()
    cleaned = cleaned
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: "-")
    if cleaned.count > maxLength {
        cleaned = String(cleaned.prefix(maxLength))
    }
    cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-._ "))
    return cleaned.isEmpty ? nil : cleaned
}

/// How much a line looks like a usable title: tall text scores high,
/// but lines made mostly of digits/punctuation (chart axes, totals) are demoted.
func titleScore(_ line: Line) -> Double {
    let letters = line.text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
    let letterRatio = Double(letters) / Double(max(line.text.count, 1))
    return Double(line.box.height) * (0.2 + letterRatio)
}

/// Picks the most title-like text: the tallest, wordiest lines,
/// re-ordered top-to-bottom as they appear in the image.
func suggestName(from lines: [Line], maxLength: Int) -> String? {
    guard !lines.isEmpty else { return nil }
    let byHeight = lines.sorted { titleScore($0) > titleScore($1) }
    var picked = [byHeight[0]]
    var length = byHeight[0].text.count
    for line in byHeight.dropFirst() where length < 12 {
        picked.append(line)
        length += line.text.count
    }
    // Vision's coordinates start at the bottom-left, so higher midY = higher on screen.
    picked.sort { $0.box.midY > $1.box.midY }
    return sanitize(picked.map(\.text).joined(separator: " "), maxLength: maxLength)
}

// MARK: - Renaming

let dateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}()

func availableDestination(directory: URL, baseName: String, ext: String) -> URL {
    var candidate = directory.appendingPathComponent(baseName + "." + ext)
    var counter = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
        candidate = directory.appendingPathComponent("\(baseName)-\(counter).\(ext)")
        counter += 1
    }
    return candidate
}

/// Returns the new file name, or nil if the file was skipped.
/// Name priority: game keyword match > frontmost app (watch mode) > OCR title.
@discardableResult
func processFile(_ url: URL, frontmostApp: String? = nil) -> String? {
    let lines: [Line]
    do {
        lines = try recognizeLines(in: url)
    } catch {
        print("✗ \(url.lastPathComponent): \(error.localizedDescription)")
        return nil
    }
    var parts: [String] = []
    if let game = matchGame(in: lines) {
        parts.append(game)
    } else if let app = frontmostApp, let cleanApp = sanitize(app, maxLength: 30) {
        parts.append(cleanApp)
    }
    if let title = suggestName(from: lines, maxLength: options.maxLength),
       title != parts.first {
        parts.append(title)
    }
    guard !parts.isEmpty else {
        print("– \(url.lastPathComponent): no readable text, skipped")
        return nil
    }
    var name = parts.joined(separator: "_")
    if options.datePrefix {
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        name = dateFormatter.string(from: created) + "_" + name
    }
    let ext = url.pathExtension.lowercased()
    if name + "." + ext == url.lastPathComponent {
        print("= \(url.lastPathComponent): already named, skipped")
        return nil
    }
    let destination = availableDestination(
        directory: url.deletingLastPathComponent(),
        baseName: name,
        ext: ext
    )
    if options.dryRun {
        print("→ \(url.lastPathComponent)  ⇒  \(destination.lastPathComponent)  (dry run)")
        return nil
    }
    do {
        try FileManager.default.moveItem(at: url, to: destination)
        print("✓ \(url.lastPathComponent)  ⇒  \(destination.lastPathComponent)")
        return destination.lastPathComponent
    } catch {
        print("✗ \(url.lastPathComponent): \(error.localizedDescription)")
        return nil
    }
}

func isImageFile(_ url: URL) -> Bool {
    !url.lastPathComponent.hasPrefix(".") && imageExtensions.contains(url.pathExtension.lowercased())
}

func imageFiles(in directory: URL) -> [URL] {
    let contents = (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )) ?? []
    return contents.filter(isImageFile).sorted { $0.lastPathComponent < $1.lastPathComponent }
}

// MARK: - Watch mode

func watchDirectory(_ directory: URL) -> Never {
    let descriptor = open(directory.path, O_EVTONLY)
    guard descriptor >= 0 else { fail("cannot watch \(directory.path)") }

    var known = Set(imageFiles(in: directory).map(\.lastPathComponent))
    let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: .write,
        queue: .main
    )
    source.setEventHandler {
        let current = Set(imageFiles(in: directory).map(\.lastPathComponent))
        let added = current.subtracting(known)
        known = current
        // Capture the frontmost app right away — it tells us what the user
        // was doing when the screenshot was taken.
        let systemApps: Set<String> = ["截圖", "Screenshot", "screencaptureui", "loginwindow"]
        var frontmostApp = NSWorkspace.shared.frontmostApplication?.localizedName
        if let app = frontmostApp, systemApps.contains(app) { frontmostApp = nil }
        for name in added {
            // Give the screenshot process a moment to finish writing the file.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let url = directory.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                if let newName = processFile(url, frontmostApp: frontmostApp) {
                    known.remove(name)
                    known.insert(newName)
                }
            }
        }
    }
    source.resume()
    print("Watching \(directory.path) — \(known.count) existing image(s) left untouched. Ctrl-C to stop.")
    dispatchMain()
}

// MARK: - Main

if options.watch {
    guard inputPaths.count == 1 else { fail("--watch takes exactly one folder") }
    let directory = URL(fileURLWithPath: (inputPaths[0] as NSString).expandingTildeInPath)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
          isDirectory.boolValue else {
        fail("\(inputPaths[0]) is not a folder")
    }
    watchDirectory(directory)
}

for path in inputPaths {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        print("✗ \(path): no such file")
        continue
    }
    if isDirectory.boolValue {
        let files = imageFiles(in: url)
        if files.isEmpty { print("– \(path): no images found") }
        for file in files { processFile(file) }
    } else if isImageFile(url) {
        processFile(url)
    } else {
        print("– \(path): not an image, skipped")
    }
}
