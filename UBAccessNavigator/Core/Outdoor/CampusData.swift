import Foundation

// The outdoor map of the Davis Hall demo area. Edit this file to fix a position.
//
// Coordinates come from OpenStreetMap (© OpenStreetMap contributors). The building
// outline was checked against New York State aerial photos (about ±2 m).
// The two doors are inferred from sidewalks that end at the wall: confirm them on site.
// To move a door, stand at it, read the latitude/longitude from Apple Maps (tap the blue
// dot), and change its node below.

extension CampusGraph {
    static let davisDemo = CampusGraph(
        nodes: [
            Node(id: "walk_west_end", position: LatLon(43.0030233, -78.7886491), note: "West end of demo area, north walkway"),
            Node(id: "walk_west_plaza", position: LatLon(43.0030255, -78.7880727), note: "Junction to west plaza"),
            Node(id: "west_plaza_end", position: LatLon(43.0028980, -78.7880727), note: "Plaza between Ketter and Davis"),
            Node(id: "walk_davis_north", position: LatLon(43.0030273, -78.7875943), note: "Junction to Davis north door"),
            Node(id: "davis_north_door", position: LatLon(43.0029700, -78.7875943), note: "Davis Hall north entrance"),
            Node(id: "walk_east_corner", position: LatLon(43.0030303, -78.7867849), note: "North walkway meets east sidewalk"),
            Node(id: "east_sidewalk_s", position: LatLon(43.0028440, -78.7867726), note: "East sidewalk, south end"),
            Node(id: "davis_east_door", position: LatLon(43.0028440, -78.7868340), note: "Davis Hall east entrance"),
        ],
        edges: [
            Edge(from: "walk_west_end", to: "walk_west_plaza"),      // about 47 m
            Edge(from: "walk_west_plaza", to: "west_plaza_end"),     // about 14 m
            Edge(from: "walk_west_plaza", to: "walk_davis_north"),   // about 39 m
            Edge(from: "walk_davis_north", to: "davis_north_door"),  // about 6 m
            Edge(from: "walk_davis_north", to: "walk_east_corner"),  // about 66 m
            Edge(from: "walk_east_corner", to: "east_sidewalk_s"),   // about 21 m
            Edge(from: "east_sidewalk_s", to: "davis_east_door"),    // about 5 m
        ],
        buildings: [
            Building(id: "davis", name: "Davis Hall", outline: davisOutline),
        ],
        destinations: [
            Destination(nodeID: "davis_north_door", name: "Davis Hall north entrance",
                        buildingID: "davis", indoorLandmarkID: "north-entrance"),
            Destination(nodeID: "davis_east_door", name: "Davis Hall east entrance",
                        buildingID: "davis", indoorLandmarkID: "east-entrance"),
        ]
    )

    /// Davis Hall's outline: OpenStreetMap way 640343736, in order.
    private static let davisOutline: [LatLon] = [
        (43.0026463, -78.7870898), (43.0026462, -78.7872019), (43.0026460, -78.7874986), (43.0025449, -78.7874984),
        (43.0023129, -78.7874980), (43.0023659, -78.7877575), (43.0023962, -78.7877575), (43.0023963, -78.7878051),
        (43.0024864, -78.7878050), (43.0030132, -78.7878044), (43.0029744, -78.7876327), (43.0029744, -78.7875888),
        (43.0029744, -78.7875449), (43.0029391, -78.7875449), (43.0029298, -78.7874991), (43.0029568, -78.7874993),
        (43.0029592, -78.7867724), (43.0028538, -78.7867952), (43.0028538, -78.7868287), (43.0028434, -78.7868287),
        (43.0028337, -78.7868287), (43.0028317, -78.7868093), (43.0026748, -78.7868086), (43.0026747, -78.7868442),
        (43.0026465, -78.7868440),
    ].map { LatLon($0.0, $0.1) }
}
