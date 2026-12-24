import SwiftUI
import Photos

struct ImageGalleryView: View {
    let images: [FeedImage]
    let initialIndex: Int
    @Environment(\.dismiss) private var dismiss

    @State private var currentIndex: Int
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var dragOffsetY: CGFloat = 0
    @State private var saveToast: String?

    init(images: [FeedImage], initialIndex: Int) {
        self.images = images
        self.initialIndex = initialIndex
        _currentIndex = State(initialValue: min(max(initialIndex, 0), max(0, images.count - 1)))
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(max(0.25, 1.0 - abs(dragOffsetY) / 400.0))
                .ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    ZoomableImagePage(image: image, scale: index == currentIndex ? $scale : .constant(1.0), lastScale: index == currentIndex ? $lastScale : .constant(1.0))
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragOffsetY)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        guard scale <= 1.01, abs(value.translation.height) > abs(value.translation.width) else { return }
                        dragOffsetY = value.translation.height
                    }
                    .onEnded { value in
                        if abs(value.translation.height) > 120 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                dragOffsetY = 0
                            }
                        }
                    }
            )

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.ultraThinMaterial.opacity(0.6), in: Circle())
                    }

                    Spacer()

                    if images.count > 1 {
                        Text("\(currentIndex + 1) / \(images.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial.opacity(0.6), in: Capsule())
                    }

                    Spacer()

                    Button {
                        Task { await saveCurrentImage() }
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.ultraThinMaterial.opacity(0.6), in: Circle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                if let saveToast {
                    Text(saveToast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.bottom, 28)
                        .transition(.opacity)
                }
            }
        }
        .onChange(of: currentIndex) { _, _ in
            scale = 1.0
            lastScale = 1.0
        }
    }

    private func saveCurrentImage() async {
        guard images.indices.contains(currentIndex),
              let url = URL(string: images[currentIndex].largeUrl) else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let uiImage = UIImage(data: data) else {
                showToast("图片格式不支持")
                return
            }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                showToast("请在系统设置中允许访问相册")
                return
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
            }
            showToast("已保存到相册")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { saveToast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { saveToast = nil }
        }
    }
}

private struct ZoomableImagePage: View {
    let image: FeedImage
    @Binding var scale: CGFloat
    @Binding var lastScale: CGFloat

    var body: some View {
        AsyncImage(url: URL(string: image.largeUrl)) { phase in
            switch phase {
            case .empty:
                ZStack {
                    if let thumb = URL(string: image.thumbnailUrl) {
                        AsyncImage(url: thumb) { p in
                            if let img = p.image {
                                img.resizable().scaledToFit().blur(radius: 2)
                            }
                        }
                    }
                    ProgressView().tint(.white)
                }
            case .success(let img):
                img
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value.magnification, 1.0), 4.0)
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            if scale > 1.2 {
                                scale = 1.0
                                lastScale = 1.0
                            } else {
                                scale = 2.4
                                lastScale = 2.4
                            }
                        }
                    }
            case .failure:
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.gray)
                    Text("图片加载失败")
                        .font(.footnote)
                        .foregroundStyle(.gray)
                }
            @unknown default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
