#!/usr/bin/env swift
// Run from the repository root with: swift macOS/Build.swift
import AppKit
import Foundation

let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().standardizedFileURL
let files = FileManager.default
let name = "Pushover Agent"
let executable = "PushoverAgent"
let identifier = "com.ramirm-notch.PushoverAgent"
let version = "1.0.1"

struct BuildError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@discardableResult
func run(_ tool: String, _ arguments: [String], capture: Bool = false) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
    task.arguments = arguments
    let output = capture ? Pipe() : nil
    if let output { task.standardOutput = output }
    try task.run()
    let data = output?.fileHandleForReading.readDataToEndOfFile() ?? Data()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw BuildError("\(tool) exited with status \(task.terminationStatus)") }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func compile(_ architecture: String) throws -> String {
    let scratch = package.appendingPathComponent(".build/universal/\(architecture)")
    let arguments = ["swift", "build", "--disable-sandbox", "--configuration", "release",
                     "--package-path", package.path, "--scratch-path", scratch.path,
                     "--cache-path", scratch.appendingPathComponent("cache").path,
                     "--triple", "\(architecture)-apple-macosx14.0", "--product", executable]
    try run("xcrun", arguments)
    let directory = try run("xcrun", arguments + ["--show-bin-path"], capture: true)
    return URL(fileURLWithPath: directory).appendingPathComponent(executable).path
}

func renderIcon(size: Int) throws -> CGImage {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { throw BuildError("Cannot create icon surface") }
    let context = graphics.cgContext
    let scale = CGFloat(size) / 1024
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)
    let white = CGColor(gray: 1, alpha: 1)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 188, cornerHeight: 188, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 25 * scale,
                      color: CGColor(red: 0.02, green: 0.13, blue: 0.28, alpha: 0.35))
    context.addPath(tile)
    context.setFillColor(white)
    context.fillPath()
    context.restoreGState()

    let colors = [CGColor(red: 0.18, green: 0.48, blue: 1, alpha: 1),
                  CGColor(red: 0.04, green: 0.26, blue: 0.75, alpha: 1),
                  CGColor(red: 0.01, green: 0.69, blue: 0.69, alpha: 1)]
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                    locations: [0, 0.46, 1]) else { throw BuildError("Cannot create gradient") }
    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(gradient, start: CGPoint(x: 168, y: 80), end: CGPoint(x: 830, y: 930),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.addPath(tile)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.17))
    context.setLineWidth(10)
    context.strokePath()
    context.restoreGState()

    // Draw the bell as one silhouette so the crown and rim share a single shadow.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 18 * scale,
                      color: CGColor(red: 0.01, green: 0.11, blue: 0.35, alpha: 0.24))
    context.setFillColor(white)
    context.move(to: CGPoint(x: 454, y: 293))
    context.addCurve(to: CGPoint(x: 554, y: 293), control1: CGPoint(x: 454, y: 212), control2: CGPoint(x: 554, y: 212))
    context.addCurve(to: CGPoint(x: 689, y: 485), control1: CGPoint(x: 640, y: 317), control2: CGPoint(x: 689, y: 392))
    context.addCurve(to: CGPoint(x: 749, y: 629), control1: CGPoint(x: 689, y: 578), control2: CGPoint(x: 721, y: 598))
    context.addCurve(to: CGPoint(x: 714, y: 699), control1: CGPoint(x: 777, y: 661), control2: CGPoint(x: 754, y: 699))
    context.addLine(to: CGPoint(x: 294, y: 699))
    context.addCurve(to: CGPoint(x: 259, y: 629), control1: CGPoint(x: 254, y: 699), control2: CGPoint(x: 231, y: 661))
    context.addCurve(to: CGPoint(x: 319, y: 485), control1: CGPoint(x: 287, y: 598), control2: CGPoint(x: 319, y: 578))
    context.addCurve(to: CGPoint(x: 454, y: 293), control1: CGPoint(x: 319, y: 392), control2: CGPoint(x: 368, y: 317))
    context.closePath()
    context.move(to: CGPoint(x: 427, y: 733))
    context.addCurve(to: CGPoint(x: 581, y: 733), control1: CGPoint(x: 441, y: 825), control2: CGPoint(x: 567, y: 825))
    context.closePath()
    context.fillPath()
    context.restoreGState()

    context.setFillColor(CGColor(red: 0.05, green: 0.30, blue: 0.74, alpha: 1))
    context.fillEllipse(in: CGRect(x: 579, y: 189, width: 246, height: 246))
    context.setFillColor(CGColor(red: 0.26, green: 0.98, blue: 0.63, alpha: 1))
    context.fillEllipse(in: CGRect(x: 607, y: 217, width: 190, height: 190))
    guard let image = bitmap.cgImage else { throw BuildError("Cannot render icon") }
    return image
}

func createIcon(in stage: URL, destination: URL) throws {
    let sizes = [16, 32, 128, 256, 512]
    guard let icon = CGImageDestinationCreateWithURL(destination as CFURL, "com.apple.icns" as CFString, sizes.count * 2, nil)
    else { throw BuildError("Cannot create icon destination") }
    for points in sizes {
        for scale in [1, 2] {
            let dpi = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
            CGImageDestinationAddImage(icon, try renderIcon(size: points * scale), dpi as CFDictionary)
        }
    }
    guard CGImageDestinationFinalize(icon) else { throw BuildError("Cannot encode icon") }
    // Confirm macOS can read every size of the generated ICNS before signing the app.
    let set = stage.appendingPathComponent("AppIcon.iconset")
    try run("iconutil", ["-c", "iconset", "-o", set.path, destination.path])
    guard try files.contentsOfDirectory(atPath: set.path).filter({ $0.hasSuffix(".png") }).count == sizes.count * 2
    else { throw BuildError("Incomplete icon set") }
}

func build() throws {
    let outputs = try ["arm64", "x86_64"].map(compile)
    let dist = package.appendingPathComponent("dist")
    let stage = dist.appendingPathComponent(".build-\(UUID().uuidString)")
    let app = stage.appendingPathComponent(name + ".app")
    let contents = app.appendingPathComponent("Contents")
    let binary = contents.appendingPathComponent("MacOS/" + executable)
    let icon = contents.appendingPathComponent("Resources/AppIcon.icns")
    try files.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: stage) }
    for file in [binary, icon] {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try run("lipo", ["-create"] + outputs + ["-output", binary.path])
    let architectures = try run("lipo", ["-archs", binary.path], capture: true)
    guard Set(architectures.split(separator: " ")) == ["arm64", "x86_64"] else {
        throw BuildError("Expected a universal app, found \(architectures)")
    }
    try createIcon(in: stage, destination: icon)

    let info: [String: Any] = [
        "CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleDisplayName": name,
        "CFBundleExecutable": executable, "CFBundleIconFile": "AppIcon", "CFBundlePackageType": "APPL",
        "CFBundleVersion": version, "CFBundleShortVersionString": version,
        "CFBundleInfoDictionaryVersion": "6.0", "CFBundleDevelopmentRegion": "pt_BR",
        "LSUIElement": true, "LSMinimumSystemVersion": "14.0", "NSHighResolutionCapable": true,
        "LSApplicationCategoryType": "public.app-category.utilities",
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    try run("codesign", ["--sign", "-", "--timestamp=none", app.path])
    try run("codesign", ["--verify", "--strict", "--all-architectures", app.path])

    let destination = dist.appendingPathComponent(app.lastPathComponent)
    if files.fileExists(atPath: destination.path) {
        guard Bundle(url: destination)?.bundleIdentifier == identifier else {
            throw BuildError("Refusing to replace a different app at \(destination.path)")
        }
        _ = try files.replaceItemAt(destination, withItemAt: app)
    } else {
        try files.moveItem(at: app, to: destination)
    }
    print(destination.path)
}

do {
    try build()
} catch {
    FileHandle.standardError.write(Data("Build failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
