//
//  AvatarCropView.swift
//  MinisApp
//
//  [T-avatar-crop] Crop sheet for the assistant's picture.
//
//  Before this, a picked photo was stored as-is and then clipped by the avatar
//  view — so a portrait photo of a person ended up as the middle band of their
//  face, with the interesting part cropped away and no way to fix it short of
//  editing the image in another app.
//
//  Mechanics: the photo is displayed aspect-filled inside a circular viewport
//  with pinch-zoom and drag. On "Use Photo" the same transform is applied to
//  the ORIGINAL image with UIGraphicsImageRenderer, so the result is a square
//  crop at full source resolution (capped at 1024 px, which is far more than any
//  avatar on screen needs) — not a screenshot of the preview.
//

import SwiftUI
import UIKit

struct AvatarCropView: View {
    let image: UIImage
    var onCancel: () -> Void
    var onUse: (UIImage) -> Void

    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero
    @State private var isRendering = false

    /// Longest edge of the produced crop.
    private static let outputPixels: CGFloat = 1024

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                GeometryReader { proxy in
                    let side = min(proxy.size.width, proxy.size.height)
                    ZStack {
                        Color.black
                        imageLayer(side: side)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .frame(maxHeight: .infinity)

                VStack(spacing: 6) {
                    Text("Pinch to zoom, drag to reposition.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(AppLocalized("Reset")) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            scale = 1
                            committedScale = 1
                            offset = .zero
                            committedOffset = .zero
                        }
                    }
                    .font(.footnote)
                    .disabled(isAtDefault)
                }
                .padding(.bottom, 8)
            }
            .navigationTitle(AppLocalized("Crop Picture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalized("Use Photo")) { render() }
                        .disabled(isRendering)
                }
            }
            .interactiveDismissDisabled(false)
        }
    }

    private var isAtDefault: Bool {
        abs(scale - 1) < 0.001 && offset == .zero
    }

    @ViewBuilder
    private func imageLayer(side: CGFloat) -> some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                SimultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(committedScale * value, 1), 8)
                        }
                        .onEnded { _ in
                            committedScale = scale
                            commitOffsetLimit(side: side)
                        },
                    DragGesture()
                        .onChanged { value in
                            offset = CGSize(width: committedOffset.width + value.translation.width,
                                            height: committedOffset.height + value.translation.height)
                        }
                        .onEnded { _ in
                            committedOffset = offset
                            commitOffsetLimit(side: side)
                        }
                )
            )
    }

    /// Keep the photo covering the viewport: without this the user can drag a
    /// transparent corner into the circle and save a crop with a black edge.
    private func commitOffsetLimit(side: CGFloat) {
        let effective = baseScale(side: side) * scale
        let displayed = CGSize(width: image.size.width * effective,
                               height: image.size.height * effective)
        let maxX = max(0, (displayed.width - side) / 2)
        let maxY = max(0, (displayed.height - side) / 2)
        let clamped = CGSize(width: min(max(offset.width, -maxX), maxX),
                             height: min(max(offset.height, -maxY), maxY))
        if clamped != offset {
            withAnimation(.easeOut(duration: 0.15)) {
                offset = clamped
                committedOffset = clamped
            }
        }
    }

    /// Scale that makes the image exactly cover the square viewport.
    private func baseScale(side: CGFloat) -> CGFloat {
        guard image.size.width > 0, image.size.height > 0 else { return 1 }
        return side / min(image.size.width, image.size.height)
    }

    // MARK: - Render

    private func render() {
        isRendering = true
        // The viewport side is only needed for the transform ratio; using the
        // image's own coordinate space keeps the result resolution-independent.
        let cropSide = cropSideInImagePoints()
        let origin = cropOrigin(cropSide: cropSide)
        let outputSide = min(Self.outputPixels, cropSide)
        // Everything in the canvas is scaled by k: the crop rect (cropSide wide
        // in image points) must fill the whole output square.
        let k = outputSide / max(cropSide, 1)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outputSide, height: outputSide),
                                               format: format)
        let cropped = renderer.image { _ in
            let rect = CGRect(x: -origin.x * k, y: -origin.y * k,
                              width: image.size.width * k, height: image.size.height * k)
            image.draw(in: rect)
        }
        isRendering = false
        onUse(cropped)
    }

    /// Side of the square crop, in the image's own points.
    private func cropSideInImagePoints() -> CGFloat {
        // The viewport shows `1 / (baseScale * scale)` of the image per side.
        let visible = min(image.size.width, image.size.height) / max(scale, 1)
        return max(1, visible)
    }

    /// Top-left of the crop inside the image, from the drag offset.
    private func cropOrigin(cropSide: CGFloat) -> CGPoint {
        // offset is in screen points; convert to image points by the same ratio.
        let ratio = cropSide / max(min(image.size.width, image.size.height), 1)
        let dx = offset.width * ratio
        let dy = offset.height * ratio
        let x = min(max((image.size.width - cropSide) / 2 - dx, 0), max(0, image.size.width - cropSide))
        let y = min(max((image.size.height - cropSide) / 2 - dy, 0), max(0, image.size.height - cropSide))
        return CGPoint(x: x, y: y)
    }
}
