import SwiftUI
import Photos
import UIKit

struct ImageGalleryView: View {
    let images: [FeedImage]
    let initialIndex: Int
    @Environment(\.dismiss) private var dismiss

    @State private var currentIndex: Int
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var dragOffsetY: CGFloat = 0
    @State private var saveToast: String?
    @State private var isSaving = false

    init(images: [FeedImage], initialIndex: Int) {
        self.images = images
        self.initialIndex = initialIndex
        _currentIndex = State(initialValue: min(max(initialIndex, 0), max(0, images.count - 1)))
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(max(0.22, 1.0 - abs(dragOffsetY) / 380.0))
                .ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    ZoomableImagePage(
                        image: image,
                        scale: index == currentIndex ? $scale : .constant(1.0),
                        lastScale: index == currentIndex ? $lastScale : .constant(1.0),
                        onSingleTap: { dismiss() }
                    )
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
                        if abs(value.translation.height) > 110 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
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
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }

                    Spacer()

                    if images.count > 1 {
                        Text("\(currentIndex + 1) / \(images.count)")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.45), in: Capsule())
                    }

                    Spacer()

                    Button {
                        Task { await saveCurrentImage() }
                    } label: {
                        Group {
                            if isSaving {
                                ProgressView().tint(.white).scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.down.to.line")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(isSaving)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                if let saveToast {
                    Text(saveToast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.bottom, 30)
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
        guard !isSaving, images.indices.contains(currentIndex) else { return }
        let target = images[currentIndex]
        isSaving = true
        defer { isSaving = false }
        do {
            let data = try await WeiboImageLoader.shared.fetchRawData(from: target.largeUrl)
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
            showToast("保存失败，请稍后重试")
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
    let onSingleTap: () -> Void

    @State private var fullImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let display = fullImage ?? previewImage {
                Image(uiImage: display)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value.magnification, 1.0), 5.0)
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            if scale > 1.2 {
                                scale = 1.0
                                lastScale = 1.0
                            } else {
                                scale = 2.5
                                lastScale = 2.5
                            }
                        }
                    }
                    .onTapGesture(count: 1) {
                        if scale <= 1.05 { onSingleTap() }
                    }

                if fullImage == nil {
                    ProgressView()
                        .tint(.white)
                }
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.gray)
                    Text("图片加载失败")
                        .font(.footnote)
                        .foregroundStyle(.gray)
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: image.largeUrl) {
            failed = false
            previewImage = WeiboImageLoader.shared.cachedImage(for: image.thumbnailUrl)
            if let cachedLarge = WeiboImageLoader.shared.cachedImage(for: image.largeUrl) {
                fullImage = cachedLarge
                return
            }
            if let loaded = await WeiboImageLoader.shared.loadImage(from: image.largeUrl) {
                fullImage = loaded
            } else if previewImage == nil {
                if let thumb = await WeiboImageLoader.shared.loadImage(from: image.thumbnailUrl) {
                    fullImage = thumb
                } else {
                    failed = true
                }
            }
        }
    }
}
