//
//  VisionManager.swift
//  AfterImage
//
//  Created by tmatsuda on 2022/09/20.
//

import Foundation
import Vision
import UIKit
import AVFoundation
import CoreImage

public class  VisionManager {
    private let frameRate:Double = 10.0
    private var prevTime = CMTime.zero
    public static var shared : VisionManager = VisionManager()
    public var cancel : Bool = false {
        didSet {
            if cancel {
                let next = VisionManager()
                // 選択中のAI品質を引き継ぐ
                if let level = personSegmentationRequest?.qualityLevel { next.setQualityLevel(level) }
                VisionManager.shared = next
            }
        }
    }
    private init() {}
#if DEBUG
    private var debugPersonImageCount = 0
    private var debugMaskRequestCount = 0
#endif

    lazy var personSegmentationRequest:VNGeneratePersonSegmentationRequest? = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        return request
    }()
    

    public func setQualityLevel(_ level:VNGeneratePersonSegmentationRequest.QualityLevel) {
        guard let personSegmentationRequest = self.personSegmentationRequest else { return }
        personSegmentationRequest.qualityLevel = level
    }

    public func setOutputPicelFormt(_ format:OSType) {
        guard let personSegmentationRequest = self.personSegmentationRequest  else { return }
        personSegmentationRequest.outputPixelFormat = format
    }

    
    // MARK: Segmentation
    // 前フレームの情報を使えるように、フレーム間で同じハンドラを使い続ける
    private let sequenceHandler = VNSequenceRequestHandler()

    // マスクの調整値。maskLow以下は完全な透明、maskHigh以上は完全な不透明にする。
    // 人物の周りに背景が残る場合は両方を上げ、人物が欠ける場合は両方を下げる。
    private let maskLow : CGFloat = 0.35
    private let maskHigh: CGFloat = 0.75
    // 輪郭補正の強さ（CIEdgePreserveUpsampleFilterの標準値）
    private let edgeSpatialSigma = 3.0
    private let edgeLumaSigma    = 0.15

    private var clearBackground:CIImage? = nil
    private func getClearBackground(cameraSize:CGSize) -> CIImage? {
        if clearBackground == nil || clearBackground?.extent.size != cameraSize {
            self.initClearBackground(cameraSize: cameraSize)
        }
        return clearBackground
    }
    public func initClearBackground(cameraSize:CGSize) {
        clearBackground = nil
        UIGraphicsBeginImageContext(cameraSize)
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let layer = CALayer()
        layer.frame = CGRect(origin: CGPoint(x:0,y:0), size: cameraSize)
        layer.backgroundColor = CGColor.init(gray: 0, alpha: 0)
        layer.render(in: context)
        let image = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        if let image = image { clearBackground = CIImage(image:image) }
    }
    public func personImage(ciImage:CIImage) -> CIImage? {
#if DEBUG
        debugPersonImageCount += 1
#endif
        guard let maskImage = personMaskImage(ciImage:ciImage) else {
#if DEBUG
            print("[ShadowCloneDebug][Vision] personImage skipped: mask is nil inputExtent=\(ciImage.extent)")
#endif
            // 切り抜けなかったフレームを返すと、背景ごと残像になるため使わない
            return nil
        }

        if let background = getClearBackground(cameraSize:ciImage.extent.size) {
            guard let blended = CIFilter(name: "CIBlendWithMask", parameters: [
                kCIInputImageKey: ciImage,
                kCIInputBackgroundImageKey:background,
                kCIInputMaskImageKey:maskImage])?.outputImage  else {
#if DEBUG
                print("[ShadowCloneDebug][Vision] personImage fallback: CIBlendWithMask failed inputExtent=\(ciImage.extent) maskExtent=\(maskImage.extent)")
#endif
                return ciImage
            }
#if DEBUG
            if debugPersonImageCount == 1 || debugPersonImageCount % 30 == 0 {
                print("[ShadowCloneDebug][Vision] blended person image count=\(debugPersonImageCount) inputExtent=\(ciImage.extent) maskExtent=\(maskImage.extent) backgroundExtent=\(background.extent)")
            }
#endif
            return blended
        } else {
#if DEBUG
            print("[ShadowCloneDebug][Vision] personImage fallback: clear background is nil cameraSize=\(ciImage.extent.size)")
#endif
            return ciImage
        }
    }
    
    private func personMaskImage(ciImage:CIImage) -> CIImage? {
        do {
            // request
            guard let personSegmentationRequest = personSegmentationRequest else {
#if DEBUG
                print("[ShadowCloneDebug][Vision] personMask failed: request is nil")
#endif
                return nil
            }
#if DEBUG
            debugMaskRequestCount += 1
#endif
            let request: [VNRequest] = [personSegmentationRequest]
            // perform
            try sequenceHandler.perform(request, on: ciImage)
            // result
            guard let result = personSegmentationRequest.results?.first as? VNPixelBufferObservation else {
                print("Image processing failed.Please try with another image.")
#if DEBUG
                print("[ShadowCloneDebug][Vision] personMask failed: empty results count=\(debugMaskRequestCount) inputExtent=\(ciImage.extent) quality=\(personSegmentationRequest.qualityLevel)")
#endif
                return nil
            }

            // マスクは色ではなく数値なので、色変換をかけずに読み込む
            let maskCIImage = CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
#if DEBUG
            if debugMaskRequestCount == 1 || debugMaskRequestCount % 30 == 0 {
                print("[ShadowCloneDebug][Vision] mask success count=\(debugMaskRequestCount) maskExtent=\(maskCIImage.extent) resizedTo=\(ciImage.extent.size) quality=\(personSegmentationRequest.qualityLevel)")
            }
#endif
            return refineMask(maskCIImage, guide: ciImage)

        } catch let error {
            print("Vision error \(error)")
#if DEBUG
            print("[ShadowCloneDebug][Vision] personMask exception inputExtent=\(ciImage.extent)")
#endif
            return nil
        }
    }


    /// マスクを映像の輪郭に合わせて拡大し、薄い切り抜き残りを取り除く
    private func refineMask(_ mask:CIImage, guide:CIImage) -> CIImage {
        // 1チャンネルのマスクは赤成分だけに入ることがあるため、RGBすべてに揃える
        let red = CIVector(x: 1, y: 0, z: 0, w: 0)
        let grayMask = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": red,
            "inputGVector": red,
            "inputBVector": red,
        ])

        // 映像の輪郭に沿って拡大する
        let upsampled = CIFilter(name: "CIEdgePreserveUpsampleFilter", parameters: [
            kCIInputImageKey    : guide,
            "inputSmallImage"   : grayMask,
            "inputSpatialSigma" : edgeSpatialSigma,
            "inputLumaSigma"    : edgeLumaSigma,
        ])?.outputImage
        let scaledMask: CIImage
        if let upsampled = upsampled, upsampled.extent == guide.extent {
            scaledMask = upsampled
        } else {
            scaledMask = grayMask.resize(as: guide.extent.size)
#if DEBUG
            print("[ShadowCloneDebug][Vision] edge upsample skipped extent=\(String(describing: upsampled?.extent)) expected=\(guide.extent)")
#endif
        }

        // maskLow〜maskHighを0〜1に引き伸ばす。残像を重ねたときに薄い残りが濃くなるのを防ぐ
        let scale = 1 / (maskHigh - maskLow)
        let bias  = -maskLow * scale
        return scaledMask
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector"   : CIVector(x: scale, y: 0, z: 0, w: 0),
                "inputGVector"   : CIVector(x: 0, y: scale, z: 0, w: 0),
                "inputBVector"   : CIVector(x: 0, y: 0, z: scale, w: 0),
                "inputAVector"   : CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1),
            ])
            .applyingFilter("CIColorClamp")
            .cropped(to: guide.extent)
    }

    /// 動画に記録された回転・反転から、正しい向きで表示するための向きを求める
    private func frameOrientation(_ transform:CGAffineTransform) -> CGImagePropertyOrientation {
        let matrix = [transform.a, transform.b, transform.c, transform.d].map { Int($0.rounded()) }
        switch matrix {
        case [ 0,  1, -1,  0]: return .right
        case [-1,  0,  0, -1]: return .down
        case [ 0, -1,  1,  0]: return .left
        case [-1,  0,  0,  1]: return .upMirrored
        case [ 1,  0,  0, -1]: return .downMirrored
        case [ 0,  1,  1,  0]: return .leftMirrored
        case [ 0, -1, -1,  0]: return .rightMirrored
        default:               return .up
        }
    }


    // MARK: Rectangle
    public func swapBackgroundOfPersonVideo(videoURL:URL, backgroundUIImage: UIImage, codec: AVVideoCodecType, _ completion: ((_ err: NSError?, _ filteredVideoURL: URL?) -> Void)?) {

        guard let _ = CIImage(image: backgroundUIImage) else { print("background image is nil") ; return}

        applyProcessingOnVideo(videoURL: videoURL, codec: codec, { pixelBuffer, _, orientation in
            
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            if orientation != .up {
                ciImage = ciImage.oriented(orientation)
            }
            
            let personCIImage = ciImage
            let backgroundCIImage = ciImage
            var maskCIImage:CIImage
            let handler = VNImageRequestHandler(ciImage: personCIImage, options: [:])
            do {
                guard let personSegmentationRequest = self.personSegmentationRequest  else { return ciImage }
                try handler.perform([personSegmentationRequest])
                guard let result = personSegmentationRequest.results?.first
                        else { print("Image processing failed.Please try with another image.") ; return ciImage }
                let maskImage = CIImage(cvPixelBuffer: result.pixelBuffer)
                let scaledMask = maskImage.resize(as: CGSize(width: ciImage.extent.width, height: ciImage.extent.height))
                guard let safeCGImage = ciContext.createCGImage(scaledMask, from: scaledMask.extent) else { print("Image processing failed.Please try with another image.") ; return ciImage }
                maskCIImage = CIImage(cgImage: safeCGImage)
            } catch let error {
                print("Vision error \(error)")
                return ciImage
            }

            let backgroundImageSize = backgroundCIImage.extent
            let originalSize = personCIImage.extent
            var scale:CGFloat = 1
            let widthScale =  originalSize.width / backgroundImageSize.width
            let heightScale = originalSize.height / backgroundImageSize.height
            if widthScale > heightScale {
                scale = personCIImage.extent.width / backgroundImageSize.width
            } else {
                scale = personCIImage.extent.height / backgroundImageSize.height
            }
            let scaledBG = backgroundCIImage.resize(as: CGSize(width: backgroundCIImage.extent.width*scale, height: backgroundCIImage.extent.height*scale))
            let BGCenter = CGPoint(x: scaledBG.extent.width/2, y: scaledBG.extent.height/2)
            let originalExtent = personCIImage.extent
            let cropRect = CGRect(x: BGCenter.x-(originalExtent.width/2), y: BGCenter.y-(originalExtent.height/2), width: originalExtent.width, height: originalExtent.height)
            let croppedBG = scaledBG.cropped(to: cropRect)
            let translate = CGAffineTransform(translationX: -croppedBG.extent.minX, y: -croppedBG.extent.minY)
            let traslatedBG = croppedBG.transformed(by: translate)
            guard let blended = CIFilter(name: "CIBlendWithMask", parameters: [
                kCIInputImageKey: personCIImage,
                kCIInputBackgroundImageKey:traslatedBG,
                kCIInputMaskImageKey:maskCIImage])?.outputImage else { return ciImage }
            return blended
            
        } , { err, processedVideoURL in
            guard err == nil else { print(err?.localizedDescription ?? "" ); return }
            completion?(err,processedVideoURL)
        })
    }

    public func applyProcessingOnVideo(videoURL:URL, codec: AVVideoCodecType = .hevc, _ processingFunction: @escaping ((CVImageBuffer, CMTime, CGImagePropertyOrientation) -> CIImage?), _ completion: ((_ err: NSError?, _ processedVideoURL: URL?) -> Void)?) {
        var frame:Int = 0
        let asset = AVURLAsset(url: videoURL)
        let err: NSError = NSError.init(domain: " VisionManager", code: 999, userInfo: [NSLocalizedDescriptionKey: "Video Processing Failed"])
        let writingDestinationUrl: URL  = URL(fileURLWithPath: (NSTemporaryDirectory() + UUID().uuidString + ".mp4"))
        
        // setup
        guard let reader: AVAssetReader = try? AVAssetReader.init(asset: asset) else {
            completion?(err, nil)
            return
        }

        guard let writer: AVAssetWriter = try? AVAssetWriter(outputURL: writingDestinationUrl, fileType: AVFileType.mov) else {
            completion?(err, nil)
            return
        }
        
        var onetimeCompletion = completion
        // setup finish closure
        var audioFinished: Bool = false
        var videoFinished: Bool = false
        var completed:     Bool = false
        let writtingFinished: (() -> Void) = {
            if audioFinished == true && videoFinished == true {
                writer.finishWriting {
                    if writer.status == .completed {
                        onetimeCompletion?(nil, writingDestinationUrl)
                    } else {
                        onetimeCompletion?((writer.error as NSError?) ?? err, nil)
                    }
                    onetimeCompletion = nil
                    completed = true
                }
                reader.cancelReading()
            }
        }

        // prepare video reader
        let readerVideoOutput: AVAssetReaderTrackOutput = AVAssetReaderTrackOutput(
            track: asset.tracks(withMediaType: AVMediaType.video)[0],
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
            ]
        )

        reader.add(readerVideoOutput)
        // prepare audio reader

        var readerAudioOutput: AVAssetReaderTrackOutput!
        if asset.tracks(withMediaType: AVMediaType.audio).count <= 0 {
            audioFinished = true
        } else {
            readerAudioOutput = AVAssetReaderTrackOutput.init(
                track: asset.tracks(withMediaType: AVMediaType.audio)[0],
                outputSettings: [
                    AVSampleRateKey: 44100,
                    AVFormatIDKey:   kAudioFormatLinearPCM,
                ]
            )

            if reader.canAdd(readerAudioOutput) {
                reader.add(readerAudioOutput)
            } else {
                print("Cannot add audio output reader")
                audioFinished = true
            }
        }

        // prepare video input
        let videoTrack  = asset.tracks(withMediaType: AVMediaType.video)[0]
        let orientation = frameOrientation(videoTrack.preferredTransform)
        // 90度回転を含む向きでは縦横が入れ替わる
        let isSwapped   = [.left, .right, .leftMirrored, .rightMirrored].contains(orientation)
        let naturalSize = videoTrack.naturalSize

        let writerVideoInput = AVAssetWriterInput.init(
            mediaType: AVMediaType.video,
            outputSettings:
                [
                AVVideoCodecKey:                 codec,
                AVVideoWidthKey:                 isSwapped ? naturalSize.height : naturalSize.width,
                AVVideoHeightKey:                isSwapped ? naturalSize.width  : naturalSize.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: videoTrack.estimatedDataRate,
                    AVVideoProfileLevelKey : codec == .hevc ? "HEVC_Main_AutoLevel" : "H264_Main_AutoLevel"
                ],
            ]
        )
        writerVideoInput.expectsMediaDataInRealTime = false
        // フレーム自体を正しい向きに直して書き込むため、回転情報は付けない
        writerVideoInput.transform = orientation == .up ? videoTrack.preferredTransform : .identity
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerVideoInput, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: Int(AVCaptureManager.pixcelFormat)])
        writer.add(writerVideoInput)

        // prepare writer input for audio
        var writerAudioInput: AVAssetWriterInput! = nil
        if asset.tracks(withMediaType: AVMediaType.audio).count > 0 {
            let formatDesc: [Any] = asset.tracks(withMediaType: AVMediaType.audio)[0].formatDescriptions
            var channels: UInt32 = 1
            var sampleRate: Float64 = 44100.000000
            for i in 0 ..< formatDesc.count {
                guard let bobTheDesc: UnsafePointer<AudioStreamBasicDescription> = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc[i] as! CMAudioFormatDescription) else {
                    continue
                }
                channels = bobTheDesc.pointee.mChannelsPerFrame
                sampleRate = bobTheDesc.pointee.mSampleRate
                break
            }

            writerAudioInput = AVAssetWriterInput.init(
                mediaType: AVMediaType.audio,
                outputSettings: [
                    AVFormatIDKey:         kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey:       sampleRate,
                ]
            )
            writerAudioInput.expectsMediaDataInRealTime = true
            writer.add(writerAudioInput)
        }

        // write
        let videoQueue = DispatchQueue.init(label: "videoQueue")
        let audioQueue = DispatchQueue.init(label: "audioQueue")
        writer.startWriting()
        reader.startReading()
        writer.startSession(atSourceTime: CMTime.zero)
        
        self.prevTime = CMTime.zero
        // write video
        writerVideoInput.requestMediaDataWhenReady(on: videoQueue) {
            while writerVideoInput.isReadyForMoreMediaData{
                if completed { return }
                autoreleasepool {
                    if let buffer = readerVideoOutput.copyNextSampleBuffer(),
                       let pixelBuffer = CMSampleBufferGetImageBuffer(buffer),
                       !self.cancel {
                        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
                        let currentTime = CMSampleBufferGetPresentationTimeStamp(buffer)
                        
                        if self.prevTime == CMTime.zero {
                            // nop
                        } else if CMTimeSubtract(currentTime, self.prevTime).seconds < (1.0 / self.frameRate) {
                            // framerate以下は削除
                            //return;
                        }
                        
                        self.prevTime = currentTime
                        
                        frame += 1

                        guard let outCIImage = processingFunction(pixelBuffer, currentTime, orientation) else { print("Video Processing Failed") ; return }
                        let presentationTime = CMSampleBufferGetOutputPresentationTimeStamp(buffer)
                        guard let convImageBuffer = outCIImage.pixelBuffer(cgSize: outCIImage.extent.size, pixcelFormat: pixelFormat) else { return }

                        pixelBufferAdaptor.append(convImageBuffer, withPresentationTime: presentationTime)
                    } else {
                        writerVideoInput.markAsFinished()
                        DispatchQueue.main.async {
                            videoFinished = true
                            writtingFinished()
                        }
                    }
                }
            }
        }
        if writerAudioInput != nil {
            writerAudioInput.requestMediaDataWhenReady(on: audioQueue) {
                while writerAudioInput.isReadyForMoreMediaData {
                    if completed { return }
                    autoreleasepool {
                        let buffer = readerAudioOutput.copyNextSampleBuffer()
                        if buffer != nil, !self.cancel {
                            writerAudioInput.append(buffer!)
                        } else {
                            writerAudioInput.markAsFinished()
                            DispatchQueue.main.async {
                                audioFinished = true
                                writtingFinished()
                            }
                        }
                    }
                }
            }
        }
    }

    func scaleMaskImage(maskCIImage:CIImage, originalCIImage:CIImage) -> CIImage {
        let scaledMaskCIImage = maskCIImage.resize(as: originalCIImage.extent.size)
        return scaledMaskCIImage
    }

    public func getCorrectOrientationUIImage(uiImage:UIImage) -> UIImage {
            var newImage = UIImage()
            switch uiImage.imageOrientation.rawValue {
            case 1:
                guard let orientedCIImage = CIImage(image: uiImage)?.oriented(CGImagePropertyOrientation.down),
                      let cgImage = ciContext.createCGImage(orientedCIImage, from: orientedCIImage.extent) else { return uiImage}
                newImage = UIImage(cgImage: cgImage)

            case 3:
                guard let orientedCIImage = CIImage(image: uiImage)?.oriented(CGImagePropertyOrientation.right),
                        let cgImage = ciContext.createCGImage(orientedCIImage, from: orientedCIImage.extent) else { return uiImage}
                newImage = UIImage(cgImage: cgImage)

            default:
                newImage = uiImage
            }

        return newImage

    }

}
