import Foundation
import MapKit
import CoreLocation
import UserNotifications

extension MKPolyline {
    var firstCoordinate: CLLocationCoordinate2D? {
        guard pointCount > 0 else { return nil }
        return points()[0].coordinate
    }
    
    func distance(from location: CLLocation) -> CLLocationDistance {
        var minDistance = CLLocationDistance.greatestFiniteMagnitude
        let pts = points()
        for i in 0..<pointCount {
            let coord = pts[i].coordinate
            let d = location.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
            if d < minDistance { minDistance = d }
        }
        return minDistance
    }
}

final class NavigationManager: NSObject, ObservableObject, CLLocationManagerDelegate, UNUserNotificationCenterDelegate {
    @Published var userLocation: CLLocation?
    @Published var searchResults: [MKMapItem] = []
    @Published var selectedDestination: MKMapItem?
    @Published var currentRoute: MKRoute?
    @Published var isNavigating = false
    @Published var currentInstruction = "Chưa bắt đầu dẫn đường"
    @Published var distanceToNextTurn: CLLocationDistance = 0
    @Published var statusMessage = ""
    
    private let locationManager = CLLocationManager()
    private var currentStepIndex = 0
    private var notifiedMilestones: Set<String> = []
    private var lastRerouteTime: Date = .distantPast
    
    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = 5
        
        UNUserNotificationCenter.current().delegate = self
    }
    
    func requestPermissions() {
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                if !granted {
                    self.statusMessage = "Hãy cấp quyền Thông báo trong Cài đặt iPhone để đồng hồ rung."
                }
            }
        }
    }
    
    // Tìm kiếm địa điểm (miễn phí bằng MapKit)
    func searchPlace(query: String) {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = []
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let loc = userLocation {
            request.region = MKCoordinateRegion(
                center: loc.coordinate,
                latitudinalMeters: 20000,
                longitudinalMeters: 20000
            )
        }
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                self?.searchResults = response?.mapItems ?? []
            }
        }
    }
    
    // Tính tuyến đường
    func calculateRoute(to destination: MKMapItem, autoStart: Bool = false) {
        guard let originCoord = userLocation?.coordinate else {
            statusMessage = "Đang chờ tín hiệu GPS..."
            return
        }
        selectedDestination = destination
        searchResults = []
        
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: originCoord))
        request.destination = destination
        request.transportType = .automobile
        
        MKDirections(request: request).calculate { [weak self] response, error in
            DispatchQueue.main.async {
                guard let self = self, let route = response?.routes.first else {
                    self?.statusMessage = "Không tìm được đường đi: \(error?.localizedDescription ?? "")"
                    return
                }
                self.currentRoute = route
                self.currentStepIndex = 0
                self.notifiedMilestones.removeAll()
                self.statusMessage = String(format: "Quãng đường: %.1f km (~%.0f phút)", route.distance / 1000, route.expectedTravelTime / 60)
                
                if autoStart {
                    self.startNavigation()
                }
            }
        }
    }
    
    // Bắt đầu chạy nền dẫn đường
    func startNavigation() {
        guard let route = currentRoute, !route.steps.isEmpty else { return }
        isNavigating = true
        currentStepIndex = 0
        notifiedMilestones.removeAll()
        
        // Kích hoạt GPS chạy nền khi khóa màn hình
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.startUpdatingLocation()
        
        let firstNextIndex = route.steps.count > 1 ? 1 : 0
        let firstText = route.steps[firstNextIndex].instructions
        currentInstruction = firstText.isEmpty ? "Đi theo tuyến đường" : firstText
        
        sendWatchNotification(
            title: "BAT DAU DAN DUONG",
            body: formatDirection(instruction: currentInstruction, distance: route.steps[0].distance)
        )
    }
    
    func stopNavigation() {
        isNavigating = false
        locationManager.allowsBackgroundLocationUpdates = false
        currentInstruction = "Đã dừng dẫn đường"
        distanceToNextTurn = 0
    }
    
    // Nút test nhanh để kiểm tra rung trên Redmi Watch 3 Active (bấm xong khóa màn hình trong 5 giây)
    func sendTestNotification() {
        let content = UNMutableNotificationContent()
        content.title = ">>> RE PHAI - 50m"
        content.body = "Vao duong Chua Thong (Test WatchNav)"
        content.sound = .default
        
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let req = UNNotificationRequest(identifier: "watchnav_test", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
        statusMessage = "Hãy KHÓA MÀN HÌNH iPhone ngay, 5 giây nữa đồng hồ sẽ rung!"
    }
    
    // MARK: - CLLocationManagerDelegate
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        DispatchQueue.main.async {
            self.userLocation = latest
            if self.isNavigating {
                self.evaluateProgress(currentLocation: latest)
            }
        }
    }
    
    private func evaluateProgress(currentLocation: CLLocation) {
        guard let route = currentRoute else { return }
        let steps = route.steps
        let nextIndex = currentStepIndex + 1
        
        // Đã tới đích
        if nextIndex >= steps.count {
            if let destLoc = selectedDestination?.placemark.location,
               currentLocation.distance(from: destLoc) < 35 {
                sendWatchNotification(title: "[V] DA DEN DICH", body: selectedDestination?.name ?? "Điểm đến")
                stopNavigation()
            }
            return
        }
        
        let currentStep = steps[currentStepIndex]
        let nextStep = steps[nextIndex]
        
        // Kiểm tra đi lệch tuyến quá 80m -> Tự động tìm lại đường (giãn cách tối thiểu 15s)
        if currentStep.polyline.distance(from: currentLocation) > 80,
           Date().timeIntervalSince(lastRerouteTime) > 15,
           let dest = selectedDestination {
            lastRerouteTime = Date()
            sendWatchNotification(title: "[!] DANG TIM LAI DUONG", body: "Bạn vừa đi lệch tuyến")
            calculateRoute(to: dest, autoStart: true)
            return
        }
        
        guard let turnCoord = nextStep.polyline.firstCoordinate else { return }
        let turnLocation = CLLocation(latitude: turnCoord.latitude, longitude: turnCoord.longitude)
        let dist = currentLocation.distance(from: turnLocation)
        
        distanceToNextTurn = dist
        currentInstruction = nextStep.instructions
        
        // Kiểm tra đã qua ngã rẽ chưa (< 20m) -> Chuyển sang bước kế tiếp
        if dist < 20 {
            currentStepIndex += 1
            return
        }
        
        // Các mốc bắn thông báo sang đồng hồ: 300m, 100m, 35m
        let milestones: [(limit: Double, label: Int)] = [
            (35, 35),
            (100, 100),
            (300, 300)
        ]
        
        for m in milestones {
            if dist <= m.limit {
                let key = "\(nextIndex)_\(m.label)"
                if !notifiedMilestones.contains(key) {
                    notifiedMilestones.insert(key)
                    // Đánh dấu bỏ qua các mốc xa hơn để không báo ngược
                    if m.label == 35 {
                        notifiedMilestones.insert("\(nextIndex)_100")
                        notifiedMilestones.insert("\(nextIndex)_300")
                    } else if m.label == 100 {
                        notifiedMilestones.insert("\(nextIndex)_300")
                    }
                    
                    let arrowTitle = makeWatchTitle(instruction: nextStep.instructions, distance: Int(dist))
                    sendWatchNotification(title: arrowTitle, body: nextStep.instructions)
                }
                break
            }
        }
    }
    
    // Tạo tiêu đề mũi tên tối ưu cho Redmi Watch 3 Active (không lỗi font emoji)
    private func makeWatchTitle(instruction: String, distance: Int) -> String {
        let lower = instruction.lowercased()
        let distText = distance >= 1000 ? String(format: "%.1fkm", Double(distance) / 1000) : "\(distance)m"
        
        if lower.contains("trái") || lower.contains("left") {
            return "<<< RE TRAI (\(distText))"
        } else if lower.contains("phải") || lower.contains("right") {
            return "RE PHAI >>> (\(distText))"
        } else if lower.contains("quay đầu") || lower.contains("u-turn") {
            return "(U) QUAY DAU (\(distText))"
        } else if lower.contains("vòng xuyến") || lower.contains("bùng binh") || lower.contains("roundabout") {
            return "(O) VONG XUYEN (\(distText))"
        } else if lower.contains("đích") || lower.contains("destination") || lower.contains("arrive") {
            return "[V] SAP DEN (\(distText))"
        } else {
            return "^^^ DI THANG (\(distText))"
        }
    }
    
    private func formatDirection(instruction: String, distance: CLLocationDistance) -> String {
        "\(Int(distance))m - \(instruction)"
    }
    
    private func sendWatchNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        
        // Xóa thông báo dẫn đường cũ để đồng hồ ưu tiên hiện thông báo mới nhất
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["watchnav_turn"])
        
        let request = UNNotificationRequest(identifier: "watchnav_turn", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
    
    // Cho phép hiện thông báo kể cả khi app đang mở trên màn hình
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
