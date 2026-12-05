enum MapSheet: String, Identifiable {
    case saved, place, settings, layers, liveChargers
    var id: String { rawValue }
}
