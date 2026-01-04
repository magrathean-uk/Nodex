//
//  TripsMKMapView.swift
//  Teslatlas
//
//  Efficient MKMapView wrapper using MKMultiPolyline for high-performance trace rendering.
//

import SwiftUI
import MapKit
import Accelerate

struct TripsMKMapView: UIViewRepresentable {
    // If set, the map will animate to this rect.
    // The parent should only set this when it wants to force a move (e.g. initial load).
    // The view will not write back to this property.
    let cameraTargetRect: MKMapRect?
    
    let routeSegments: [AggregatedRouteSegment]
    let localPolylines: [MKPolyline]
    let onCameraChange: (MKCoordinateRegion) -> Void
    
    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsUserLocation = false
        mapView.showsCompass = false
        mapView.showsScale = false
        
        // Dark mode support
        mapView.overrideUserInterfaceStyle = .dark
        
        return mapView
    }

    func updateUIView(_ uiView: MKMapView, context: Context) {
        // Handle overlays update
        updateOverlays(in: uiView, context: context)
        
        // Handle Camera Update
        if let rect = cameraTargetRect {
            // Check if we need to move (avoid loop if already close)
            let current = uiView.visibleMapRect
            if !current.isNull && rect.width > 0 && rect.height > 0 {
                // If the target rect is different from what we last set, or if we haven't set it yet
                if context.coordinator.lastSetRect == nil || !rect.equals(context.coordinator.lastSetRect!) {
                    // Also check if current view is already showing it (user might have panned back)
                    // But usually if parent sets it, they mean it.
                    // To avoid fighting user, we rely on parent not changing this value constantly.
                    uiView.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20), animated: true)
                    context.coordinator.lastSetRect = rect
                }
            }
        }
    }

    private func updateOverlays(in mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator

        let globalChanged = coordinator.hasGlobalDataChanged(routeSegments)
        let localChanged = coordinator.hasLocalDataChanged(localPolylines)

        // If we have local polylines, always clear global overlays to prevent both from showing
        let shouldClearGlobals = !localPolylines.isEmpty && !coordinator.currentGlobalOverlays.isEmpty

        if globalChanged || shouldClearGlobals {
            if !coordinator.currentGlobalOverlays.isEmpty {
                mapView.removeOverlays(coordinator.currentGlobalOverlays)
            }

            // Only add global overlays if we don't have local ones
            let newOverlays = localPolylines.isEmpty ? coordinator.buildGlobalOverlays(from: routeSegments) : []
            if !newOverlays.isEmpty {
                mapView.addOverlays(newOverlays, level: .aboveRoads)
            }
            coordinator.currentGlobalOverlays = newOverlays
        }

        if localChanged {
             if let old = coordinator.currentLocalOverlay {
                 mapView.removeOverlay(old)
             }

            if !localPolylines.isEmpty {
                let multi = MKMultiPolyline(localPolylines)
                coordinator.currentLocalOverlay = multi
                mapView.addOverlay(multi, level: .aboveRoads)
            } else {
                coordinator.currentLocalOverlay = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    class Coordinator: NSObject, MKMapViewDelegate {
        var parent: TripsMKMapView
        var currentGlobalOverlays: [MKMultiPolyline] = []
        var currentLocalOverlay: MKMultiPolyline?
        var lastSetRect: MKMapRect?
        
        private var lastSegmentsID: UUID = UUID()
        private var lastLocalCount: Int = -1
        
        private var globalWidths: [ObjectIdentifier: CGFloat] = [:]
        private var globalOpacities: [ObjectIdentifier: Double] = [:]

        init(parent: TripsMKMapView) {
            self.parent = parent
        }

        func hasGlobalDataChanged(_ segments: [AggregatedRouteSegment]) -> Bool {
            guard !segments.isEmpty else {
                let changed = !currentGlobalOverlays.isEmpty
                lastSegmentsID = UUID()
                return changed
            }
            
            let key = segments[0].id
            if key != lastSegmentsID || currentGlobalOverlays.isEmpty {
                lastSegmentsID = key
                return true
            }
            return false
        }
        
        func hasLocalDataChanged(_ polylines: [MKPolyline]) -> Bool {
            if polylines.count != lastLocalCount {
                lastLocalCount = polylines.count
                return true
            }
            return false
        }

        func buildGlobalOverlays(from segments: [AggregatedRouteSegment]) -> [MKMultiPolyline] {
            struct StyleKey: Hashable {
                let width: Double
                let opacity: Double
            }
            
            var groups: [StyleKey: [MKPolyline]] = [:]
            
            for seg in segments {
                let key = StyleKey(width: Double(seg.lineWidth), opacity: seg.opacity)
                groups[key, default: []].append(seg.polyline)
            }
            
            var result: [MKMultiPolyline] = []
            globalWidths.removeAll()
            globalOpacities.removeAll()
            
            for (style, lines) in groups {
                let multi = MKMultiPolyline(lines)
                result.append(multi)
                globalWidths[ObjectIdentifier(multi)] = CGFloat(style.width)
                globalOpacities[ObjectIdentifier(multi)] = style.opacity
            }
            
            return result
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let multi = overlay as? MKMultiPolyline {
                if let local = currentLocalOverlay, local === multi {
                    let renderer = MKMultiPolylineRenderer(multiPolyline: multi)
                    renderer.strokeColor = UIColor.systemBlue
                    renderer.alpha = 0.60
                    renderer.lineWidth = 4.0 
                    renderer.lineJoin = .round
                    renderer.lineCap = .round
                    return renderer
                }
                
                let renderer = MKMultiPolylineRenderer(multiPolyline: multi)
                renderer.strokeColor = UIColor.systemBlue
                let width = globalWidths[ObjectIdentifier(multi)] ?? 2.0
                let opacity = globalOpacities[ObjectIdentifier(multi)] ?? 0.5
                renderer.lineWidth = width
                renderer.alpha = CGFloat(opacity)
                renderer.lineJoin = .round
                renderer.lineCap = .round
                return renderer
            }
            
            if let poly = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: poly)
                renderer.strokeColor = .blue
                renderer.lineWidth = 3.0
                return renderer
            }
            
            return MKOverlayRenderer(overlay: overlay)
        }
        
        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            parent.onCameraChange(mapView.region)
        }
    }
}

extension MKMapRect {
    func equals(_ other: MKMapRect) -> Bool {
        return self.origin.x == other.origin.x && self.origin.y == other.origin.y && self.size.width == other.size.width && self.size.height == other.size.height
    }
}
