// AI の作業記録（.jsonl）の1行から、使うところだけを取り出す型。
// 1行をまるごと辞書にすると、大きな行（コマンドの出力や読んだファイルの中身）のたびに一時的なメモリが大きくふくらむので、
// JSONDecoder で必要な項目だけを読む（ほかの項目は中身を作らずに読み飛ばす）。
// どの項目も「型が違っていても行ごと捨てない」ように、読めなければ nil にする（Node 版が JS で読むのと同じ寛容さ）。
import Foundation

/// JS の値のように扱う、型の決まっていない値（真偽と String(x) だけを使う）
struct Loose: Decodable {
  var truthy: Bool
  var str: String

  init(from d: Decoder) throws {
    let c = try d.singleValueContainer()
    if c.decodeNil() { truthy = false; str = "null"; return }
    if let s = try? c.decode(String.self) { truthy = !s.isEmpty; str = s; return }
    if let b = try? c.decode(Bool.self) { truthy = b; str = b ? "true" : "false"; return }
    if let n = try? c.decode(Double.self) { truthy = n != 0 && !n.isNaN; str = jsString(NSNumber(value: n)); return }
    truthy = true; str = "[object Object]"   // オブジェクトか配列
  }
}

extension Optional where Wrapped == Loose {
  /// JS の x || ""
  var orEmpty: String { self?.truthy == true ? self!.str : "" }
  var truthy: Bool { self?.truthy == true }
}

/// どんな JSON でも読める値（Codex の action を JSON.stringify と同じように文字に戻すために使う）
indirect enum AnyJSON: Decodable {
  case null, bool(Bool), num(Double), str(String), arr([AnyJSON]), obj([String: AnyJSON])

  private struct Key: CodingKey {
    var stringValue: String; var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  init(from d: Decoder) throws {
    if let k = try? d.container(keyedBy: Key.self) {
      var o: [String: AnyJSON] = [:]
      for key in k.allKeys { o[key.stringValue] = (try? k.decode(AnyJSON.self, forKey: key)) ?? .null }
      self = .obj(o); return
    }
    if var u = try? d.unkeyedContainer() {
      var a: [AnyJSON] = []
      while !u.isAtEnd { a.append((try? u.decode(AnyJSON.self)) ?? .null) }
      self = .arr(a); return
    }
    let c = try d.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let b = try? c.decode(Bool.self) { self = .bool(b) }
    else if let n = try? c.decode(Double.self) { self = .num(n) }
    else { self = .str((try? c.decode(String.self)) ?? "") }
  }

  /// JSON.stringify と同じ書き方（/ や日本語はそのまま）。キーの順は元と違うことがある
  var text: String {
    switch self {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .num(let n): return jsString(NSNumber(value: n))
    case .str(let s): return AnyJSON.quote(s)
    case .arr(let a): return "[" + a.map(\.text).joined(separator: ",") + "]"
    case .obj(let o): return "{" + o.map { AnyJSON.quote($0.key) + ":" + $0.value.text }.joined(separator: ",") + "}"
    }
  }

  static func quote(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default: if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
      }
    }
    return out + "\""
  }
}

// MARK: - Claude Code

struct ClaudeToolInput: Decodable {
  var file_path, notebook_path, command, description, path, skill: Loose?
  private enum K: String, CodingKey { case file_path, notebook_path, command, description, path, skill }
  init() {}
  init(from d: Decoder) throws {
    guard let k = try? d.container(keyedBy: K.self) else { return }
    file_path = try? k.decodeIfPresent(Loose.self, forKey: .file_path)
    notebook_path = try? k.decodeIfPresent(Loose.self, forKey: .notebook_path)
    command = try? k.decodeIfPresent(Loose.self, forKey: .command)
    description = try? k.decodeIfPresent(Loose.self, forKey: .description)
    path = try? k.decodeIfPresent(Loose.self, forKey: .path)
    skill = try? k.decodeIfPresent(Loose.self, forKey: .skill)
  }
}

struct ClaudeBlock: Decodable {
  var type: String?, name: String?, id: Loose?, input: ClaudeToolInput?
  private enum K: String, CodingKey { case type, name, id, input }
  init(from d: Decoder) throws {
    guard let k = try? d.container(keyedBy: K.self) else { return }
    type = try? k.decodeIfPresent(String.self, forKey: .type)
    name = try? k.decodeIfPresent(String.self, forKey: .name)
    id = try? k.decodeIfPresent(Loose.self, forKey: .id)
    input = try? k.decodeIfPresent(ClaudeToolInput.self, forKey: .input)
  }
}

enum ClaudeContent: Decodable {
  case string, blocks([ClaudeBlock]), other
  init(from d: Decoder) throws {
    if var u = try? d.unkeyedContainer() {
      var a: [ClaudeBlock] = []
      while !u.isAtEnd { if let b = try? u.decode(ClaudeBlock.self) { a.append(b) } else { break } }
      self = .blocks(a); return
    }
    let c = try d.singleValueContainer()
    self = (try? c.decode(String.self)) != nil ? .string : .other
  }
}

struct ClaudeLine: Decodable {
  var sessionId, cwd, timestamp, isSidechain, isMeta: Loose?
  var type: String?
  var originKind: String?
  var content: ClaudeContent?
  var stopReason: String?

  private enum K: String, CodingKey { case sessionId, cwd, timestamp, isSidechain, isMeta, type, origin, message }
  private enum OK: String, CodingKey { case kind }
  private enum MK: String, CodingKey { case content, stop_reason }

  init(from d: Decoder) throws {
    let k = try d.container(keyedBy: K.self)
    sessionId = try? k.decodeIfPresent(Loose.self, forKey: .sessionId)
    cwd = try? k.decodeIfPresent(Loose.self, forKey: .cwd)
    timestamp = try? k.decodeIfPresent(Loose.self, forKey: .timestamp)
    isSidechain = try? k.decodeIfPresent(Loose.self, forKey: .isSidechain)
    isMeta = try? k.decodeIfPresent(Loose.self, forKey: .isMeta)
    type = try? k.decodeIfPresent(String.self, forKey: .type)
    if let o = try? k.nestedContainer(keyedBy: OK.self, forKey: .origin) { originKind = try? o.decodeIfPresent(String.self, forKey: .kind) }
    if let m = try? k.nestedContainer(keyedBy: MK.self, forKey: .message) {
      content = try? m.decodeIfPresent(ClaudeContent.self, forKey: .content)
      stopReason = try? m.decodeIfPresent(String.self, forKey: .stop_reason)
    }
  }
}

// MARK: - Codex

struct CodexLine: Decodable {
  var type: String?
  var timestamp, cwd: Loose?
  var pType: String?
  var pCwd, pName, pArguments, pInput, pCallId, pId: Loose?
  var pAction: AnyJSON?

  private enum K: String, CodingKey { case type, timestamp, cwd, payload }
  private enum PK: String, CodingKey { case type, cwd, name, arguments, input, call_id, id, action }

  init(from d: Decoder) throws {
    let k = try d.container(keyedBy: K.self)
    type = try? k.decodeIfPresent(String.self, forKey: .type)
    timestamp = try? k.decodeIfPresent(Loose.self, forKey: .timestamp)
    cwd = try? k.decodeIfPresent(Loose.self, forKey: .cwd)
    guard let p = try? k.nestedContainer(keyedBy: PK.self, forKey: .payload) else { return }
    pType = try? p.decodeIfPresent(String.self, forKey: .type)
    pCwd = try? p.decodeIfPresent(Loose.self, forKey: .cwd)
    // 道具の呼び出しの行だけ、中身を読む（ほかの行では大きな値を読まない）
    guard type == "response_item" || type == "session_meta" || type == "turn_context" else { return }
    pName = try? p.decodeIfPresent(Loose.self, forKey: .name)
    pArguments = try? p.decodeIfPresent(Loose.self, forKey: .arguments)
    pInput = try? p.decodeIfPresent(Loose.self, forKey: .input)
    pCallId = try? p.decodeIfPresent(Loose.self, forKey: .call_id)
    pId = try? p.decodeIfPresent(Loose.self, forKey: .id)
    if pArguments == nil && pInput == nil { pAction = try? p.decodeIfPresent(AnyJSON.self, forKey: .action) }
  }
}
