//
//  AppConfig.swift
//  UAS4STEM Map
//
//  Competition-day configuration. Everything you might need to tweak at the
//  field is in this file.
//

import Foundation
import MapKit

/// ============================================================================
///  COMPETITION FIELD LOCATION — edit these three values to move the map.
/// ============================================================================
enum FieldConfig {
    /// Latitude of the center of the competition field.
    static let latitude: Double = 43.96834

    /// Longitude of the center of the competition field.
    static let longitude: Double = -88.57986

    /// How much of the world is visible, in degrees of latitude/longitude.
    /// Smaller = more zoomed in. 0.0012 is roughly a 130 m tall view.
    static let zoomSpan: Double = 0.0012

    /// The region the map starts at (and returns to via the re-center button).
    static var region: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            span: MKCoordinateSpan(latitudeDelta: zoomSpan, longitudeDelta: zoomSpan)
        )
    }
}
