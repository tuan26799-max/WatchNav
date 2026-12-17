import SwiftUI
import MapKit

struct ContentView: View {
    @StateObject private var nav = NavigationManager()
    @State private var searchText = ""
    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                // Thanh tìm điểm đến
                HStack {
                    TextField("Nhập địa chỉ cần đến...", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit { nav.searchPlace(query: searchText) }
                    
                    Button("Tìm") {
                        nav.searchPlace(query: searchText)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)
                
                // Danh sách kết quả tìm kiếm
                if !nav.searchResults.isEmpty {
                    List(nav.searchResults, id: \.self) { item in
                        Button {
                            nav.calculateRoute(to: item)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.name ?? "Địa điểm").font(.headline)
                                Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
                
                // Bản đồ hiển thị tuyến đường
                Map(position: $cameraPosition) {
                    UserAnnotation()
                    if let route = nav.currentRoute {
                        MapPolyline(route.polyline)
                            .stroke(.blue, lineWidth: 5)
                    }
                }
                .mapControls {
                    MapUserLocationButton()
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
                
                // Bảng trạng thái & nút điều khiển
                VStack(spacing: 8) {
                    if !nav.statusMessage.isEmpty {
                        Text(nav.statusMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    
                    if nav.isNavigating {
                        Text("\(Int(nav.distanceToNextTurn))m — \(nav.currentInstruction)")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        
                        Button("Dừng dẫn đường") {
                            nav.stopNavigation()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        HStack(spacing: 12) {
                            if nav.currentRoute != nil {
                                Button("Bắt đầu (Khóa máy chạy nền)") {
                                    nav.startNavigation()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                            }
                            
                            Button("Test rung đồng hồ (5s)") {
                                nav.sendTestNotification()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.bottom)
            }
            .navigationTitle("WatchNav")
            .onAppear {
                nav.requestPermissions()
            }
        }
    }
}
