import CoreGraphics
import Foundation

enum ClipKind: String {
    case video, audio, image, text, shape, layer, soundLayer, transition, timeline, unknown

    var isPicture: Bool { self == .video || self == .image || self == .timeline }
    var isPlaceable: Bool { isPicture || self == .text || self == .shape }
    var isSound: Bool { self == .audio || self == .soundLayer }
}

struct Placement: Equatable {
    var scale = 1.0
    var offsetX = 0.0
    var offsetY = 0.0
    var rotation = 0.0
}

/// One link of a clip's chain, kept as the engine wrote it.
struct Link {
    let raw: JSON
    var id: String { raw.str("id") }
    var params: JSON { raw.obj("params") ?? [:] }

    func setting(_ key: String, _ value: Any) -> Link {
        Link(raw: raw.with("params", params.with(key, value)))
    }

    static func fresh(_ id: String) -> Link {
        Link(raw: ["id": id, "params": JSON(), "enabled": true])
    }
}

struct Clip: Identifiable {
    let raw: JSON
    let id: String
    let trackId: String
    let mediaId: String
    let name: String
    let kind: ClipKind
    let start: Double
    let duration: Double
    let sourceStart: Double
    let speed: Double
    let volume: Double
    let opacity: Double
    let muted: Bool
    let placement: Placement

    init(_ raw: JSON) {
        self.raw = raw
        id = raw.str("id")
        trackId = raw.str("trackId")
        mediaId = raw.str("mediaId")
        name = raw.str("name")
        kind = ClipKind(rawValue: raw.str("kind")) ?? .unknown
        start = raw.num("start")
        duration = raw.num("duration")
        sourceStart = raw.num("sourceStart")
        speed = raw.num("speed", 1)
        volume = raw.num("volume", 1)
        opacity = raw.num("opacity", 1)
        muted = raw.flag("muted")
        placement = Placement(scale: raw.num("scale", 1), offsetX: raw.num("offsetX"),
                              offsetY: raw.num("offsetY"), rotation: raw.num("rotation"))
    }

    var end: Double { start + duration }
    var text: JSON { raw.obj("text") ?? [:] }
    var effects: [Link] { raw.list("videoEffects").map(Link.init) }
    var soundEffects: [Link] { raw.list("filters").map(Link.init) }
    var flipH: Bool { raw.flag("flipH") }
    var fadeIn: Double { raw.num("fadeIn") }
    var fadeOut: Double { raw.num("fadeOut") }
    var crop: JSON? { raw.obj("crop") }
    var masks: [JSON] { raw.list("masks") }
    var motion: JSON { raw.obj("motion") ?? [:] }

    func contains(_ time: Double) -> Bool { time >= start - 1e-6 && time < end - 1e-6 }
}

struct Track {
    let id: String
    let captions: JSON?
}

struct Media {
    let id: String
    let path: String
    let name: String
    let kind: String
    let duration: Double?
    let size: CGSize
}

/// The edit as the engine last said it.
struct ProjectView {
    var name = ""
    var timelineId = ""
    var width = 1080
    var height = 1920
    var rateNum = 30
    var rateDen = 1
    var canUndo = false
    var canRedo = false
    var tracks: [Track] = []
    var clips: [Clip] = []
    var media: [String: Media] = [:]
    var createdId: String?
    var background: JSON = ["kind": "none"]

    init() {}

    init(_ json: JSON) {
        let project = json.obj("project") ?? [:]
        let settings = json.obj("settings") ?? [:]
        let timelines = project.list("timelines")
        let active = project.str("activeTimelineId")
        let timeline = timelines.first { $0.str("id") == active } ?? timelines.first ?? [:]
        let video = timeline.obj("video") ?? settings
        name = settings.str("name")
        timelineId = timeline.str("id")
        width = max(2, video.int("width", 1080))
        height = max(2, video.int("height", 1920))
        rateNum = max(1, video.int("rateNum", 30))
        rateDen = max(1, video.int("rateDen", 1))
        canUndo = json.flag("canUndo")
        canRedo = json.flag("canRedo")
        createdId = json["createdId"] as? String
        tracks = timeline.list("tracks").map { Track(id: $0.str("id"), captions: $0.obj("captions")) }
        clips = timeline.list("clips").map(Clip.init).sorted { $0.start < $1.start }
        for item in project.list("media") {
            let entry = Media(
                id: item.str("id"), path: item.str("path"), name: item.str("name"), kind: item.str("kind"),
                duration: (item["duration"] as? NSNumber)?.doubleValue,
                size: CGSize(width: item.num("width"), height: item.num("height")))
            media[entry.id] = entry
        }
    }

    var fps: Double { Double(rateNum) / Double(rateDen) }
    var duration: Double { clips.map(\.end).max() ?? 0 }
    var size: CGSize { CGSize(width: width, height: height) }

    func clip(_ id: String?) -> Clip? {
        guard let id else { return nil }
        return clips.first { $0.id == id }
    }

    /// The main lane: the lowest with a picture on it, else the lowest.
    var mainTrack: String? {
        let pictures = Set(clips.filter { $0.kind.isPicture }.map(\.trackId))
        return tracks.first { pictures.contains($0.id) }?.id ?? tracks.first?.id
    }

    var mainClips: [Clip] {
        let main = mainTrack
        return clips.filter { $0.trackId == main && $0.kind != .transition }
    }

    /// The transition over the cut at the start of `clip`, if one is there.
    func transition(before clip: Clip) -> Clip? {
        clips.first { $0.kind == .transition && $0.start < clip.start + 1e-3 && $0.end > clip.start - 1e-3 }
    }
}

struct Param {
    let key: String
    let label: String
    let type: String
    let min: Double
    let max: Double
    let fallback: Double
    let step: Double
    let labels: [String]
    let values: [Double]

    init(_ json: JSON) {
        key = json.str("key")
        label = json.str("label").isEmpty ? json.str("key") : json.str("label")
        type = json["type"] as? String ?? "float"
        min = json.num("min", 0)
        max = json.num("max", 1)
        fallback = json.num("default", 0)
        step = json.num("step", 0)
        labels = json["labels"] as? [String] ?? []
        values = (json["values"] as? [NSNumber])?.map(\.doubleValue) ?? []
    }

    var isSlider: Bool { (type == "float" || type == "int") && max > min }
}

/// A package of the catalogue: an effect, a filter, a sound, a transition.
struct Package: Identifiable {
    let id: String
    let name: String
    let kind: String
    let category: String
    let intensity: String?
    let params: [Param]

    init(_ json: JSON) {
        id = json.str("id")
        name = json.str("name")
        kind = json.str("kind")
        category = json.str("category")
        intensity = json["intensity"] as? String
        params = json.list("params").map(Param.init)
    }

    var title: String { Names.package(id, name) }

    /// The one knob a phone shows: the intensity the package names, else
    /// its first slider.
    var mainParam: Param? {
        params.first { $0.key == intensity && $0.isSlider } ?? params.first { $0.isSlider }
    }
}

struct Segment {
    var raw: JSON
    var text: String
}

/// The commands `edit.apply` takes.
enum Do {
    static func op(_ name: String, _ fields: JSON) -> JSON { fields.with("op", name) }

    static func update(_ clip: String, _ patch: JSON) -> JSON { op("updateClip", ["clipId": clip, "patch": patch]) }
    static func transform(_ clip: String, _ p: Placement) -> JSON {
        op("setClipTransform", ["clipId": clip, "scale": p.scale, "offsetX": p.offsetX, "offsetY": p.offsetY, "rotation": p.rotation])
    }
    static func add(_ media: String, track: String, at start: Double, ripple: Bool) -> JSON {
        op("addClip", ["mediaId": media, "trackId": track, "start": start, "ripple": ripple])
    }
    static func addRun(_ media: [String], at start: Double, track: String?) -> JSON {
        op("addClipsInSequence", ["mediaIds": media, "start": start, "trackId": track ?? NSNull(), "ripple": track != nil])
    }
    static func split(_ clips: [String], at time: Double) -> JSON { op("splitClips", ["clipIds": clips, "time": time]) }
    static func remove(_ clips: [String], ripple: Bool) -> JSON { op("removeClips", ["clipIds": clips, "ripple": ripple]) }
    static func trim(_ clip: String, edge: String, delta: Double, ripple: Bool) -> JSON {
        op("trimClip", ["clipId": clip, "edge": edge, "delta": delta, "ripple": ripple])
    }
    static func move(_ moves: [(id: String, start: Double, track: String)]) -> JSON {
        op("moveClips", ["moves": moves.map { ["clipId": $0.id, "start": max(0, $0.start), "trackId": $0.track] as JSON }])
    }
    static func moveToNewTrack(_ clip: String, start: Double) -> JSON {
        op("moveClipsToNewTrack", ["moves": [["clipId": clip, "start": max(0, start)] as JSON], "bottom": false])
    }
    static func batch(_ commands: [JSON]) -> JSON { op("batch", ["commands": commands]) }
}
