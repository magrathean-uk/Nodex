//
//  DriveFullScreenMapView.swift
//  Teslatlas
//
//  Full-screen drive map.

import SwiftUI
import SwiftData
import MapKit

struct DriveFullScreenMapView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.dismiss) private var dismiss
    @Query private var driveEntities: [DriveEntity]

    let driveId: Int
    let routePolyline: MKPolyline?
    let routeCoordinates: [CLLocationCoordinate2D]
    let isLoadingRoute: Bool
    let transitionNamespace: Namespace.ID?
    let transitionId: String?
    let onClose: (() -> Void)?

    @Binding private var position: MapCameraPosition

    init(
        driveId: Int,
        routePolyline: MKPolyline? = nil,
        routeCoordinates: [CLLocationCoordinate2D] = [],
        isLoadingRoute: Bool = false,
        position: Binding<MapCameraPosition> = .constant(.automatic),
        transitionNamespace: Namespace.ID? = nil,
        transitionId: String? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.driveId = driveId
        self.routePolyline = routePolyline
        self.routeCoordinates = routeCoordinates
        self.isLoadingRoute = isLoadingRoute
        self._position = position
        self.transitionNamespace = transitionNamespace
        self.transitionId = transitionId
        self.onClose = onClose
        _driveEntities = Query(filter: #Predicate { $0.id == driveId })
    }

    private var drive: DriveEntity? { driveEntities.first }

    var body: some View {
        NavigationStack {
            ZStack {
                BackgroundGradient.driving

                mapContent
                    .ignoresSafeArea()
            }
            .navigationTitle("Drive Map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { handleClose() }
                }
            }
            .task(id: driveId) {
                fitCamera()
            }
        }
    }

    private var fallbackPolyline: MKPolyline? {
        guard let data = drive?.encodedPolyline,
              let encoded = String(data: data, encoding: .utf8),
              !encoded.isEmpty else { return nil }
        let coords = Drive.decodePolyline(encoded)
        guard coords.count > 1 else { return nil }
        return MKPolyline(coordinates: coords, count: coords.count)
    }

    @ViewBuilder
    private var mapContent: some View {
        let polyline = routePolyline ?? fallbackPolyline
        let coordinates = routeCoordinates.isEmpty ? nil : routeCoordinates
        let mapView = Group {
            if let polyline {
                Map(position: $position) {
                    MapPolyline(polyline)
                        .stroke(.blue, lineWidth: 5)

                    if let start = coordinates?.first {
                        Annotation("", coordinate: start) {
                            Circle().fill(.green).frame(width: 12, height: 12)
                        }
                    }
                    if let end = coordinates?.last {
                        Annotation("", coordinate: end) {
                            Circle().fill(.red).frame(width: 12, height: 12)
                        }
                    }
                }
            } else if isLoadingRoute {
                VStack(spacing: 12) {
                    FancyProgressBar(style: .indeterminate)
                        .frame(height: 10)
                        .frame(maxWidth: 240)
                    Text(LocalizedStringKey("Loading route"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.05))
            } else {
                ContentUnavailableView(
                    "No Route",
                    systemImage: "map",
                    description: Text("No route points are available for this drive.")
                )
            }
        }

        if let transitionNamespace, let transitionId {
            mapView.matchedGeometryEffect(id: transitionId, in: transitionNamespace)
        } else {
            mapView
        }
    }

    @MainActor
    private func fitCamera() {
        let rect: MKMapRect? = {
            if let polyline = routePolyline ?? fallbackPolyline {
                return polyline.boundingMapRect
            }
            return nil
        }()

        if let rect, !rect.isNull {
            position = .rect(rect)
        }
    }

    private func handleClose() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}
