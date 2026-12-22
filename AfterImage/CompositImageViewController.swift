//
//  CompositImageViewController.swift
//  AfterImage
//
//  Created by tmatsuda on 2022/09/21.
//

import Foundation
import UIKit
import AVFoundation

class CompositImageViewController: UIViewController{
    public weak var superVc:ViewController? = nil
    public var mainVideoView: AVPlayerLayerView? = nil

    public  var queueSize            = 5 ;
    public  var interval    :Double  = 1.0
    var imageQueue:[CIImage] = []
    private var prevTime    :CMTime = CMTime.zero
    private var icon    :CIImage? = nil
#if DEBUG
    private var debugCompositeFrameCount = 0
#endif
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        mainVideoView = UINib(nibName: "AVPlayerLayerView", bundle: nil).instantiate(withOwner: self, options: nil).first as? AVPlayerLayerView
        
        guard let uiImage = UIImage(named: "ShadowCloneIcon"),
            let icon = CIImage(image: uiImage) else { return }
        self.icon = icon
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let main = mainVideoView {
            self.view.addSubview(main)
            self.view.sendSubviewToBack(main)
            main.frame = self.view.bounds
            main.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin ,.flexibleLeftMargin, .flexibleRightMargin]
            self.mainVideoView?.setVideoSize(size:AVCaptureManager.shared.getVideoSize())
        }
    }
    

    
    func createCompositImage(imageBuffer:CVImageBuffer, currentTime:CMTime, orientation:CGImagePropertyOrientation = .up) -> CIImage {
        
        var videoImage = CIImage(cvPixelBuffer: imageBuffer)
        if orientation != .up {
            videoImage = videoImage.oriented(orientation)
        }
        
        let frameTime   = CMTimeSubtract(currentTime, self.prevTime)
        
        let currentPersonImage = VisionManager.shared.personImage(ciImage: videoImage)
        
        let currentImageQueue = imageQueue + [currentPersonImage]
        var compositImage = videoImage

#if DEBUG
        debugCompositeFrameCount += 1
        if debugCompositeFrameCount == 1 || debugCompositeFrameCount % 30 == 0 {
            print("[ShadowCloneDebug][Composite] frame=\(debugCompositeFrameCount) extent=\(videoImage.extent) frameDelta=\(frameTime.seconds) interval=\(interval) queue=\(imageQueue.count)/\(queueSize) hasPerson=\(currentPersonImage != nil) willComposite=\(imageQueue.count >= 1)")
        }
#endif
        
        if(imageQueue.count >= 1) {
            for i in 0 ..< currentImageQueue.count {
                guard let image = currentImageQueue[i],
                      let blended = CIFilter(name:"CISourceOverCompositing", parameters:[
                        kCIInputImageKey            : image,
                        kCIInputBackgroundImageKey  : compositImage
                      ])?.outputImage else { break; }
                compositImage = blended
                
            }
        }
        
        registImageIntoQueue(currentTime: currentTime, frameTime: frameTime, currentPersonImage: currentPersonImage)

        let watermarkMargin = CGFloat(24)
        let watermarkImage = icon?.transformed(by: CGAffineTransform(
            translationX: compositImage.extent.maxX - (icon?.extent.width ?? 0) - watermarkMargin,
            y: compositImage.extent.minY + watermarkMargin
        ))

        guard let icon = watermarkImage,
              let blended = CIFilter(name:"CISourceOverCompositing", parameters:[
                kCIInputImageKey            : icon,
                kCIInputBackgroundImageKey  : compositImage
                ])?.outputImage else { return compositImage }
        compositImage = blended

        return compositImage
        
    }
    
    func registImageIntoQueue(currentTime:CMTime, frameTime:CMTime, currentPersonImage:CIImage?) {
        
        if self.prevTime == CMTime.zero {
            self.prevTime = currentTime
#if DEBUG
            print("[ShadowCloneDebug][Composite] initialize prevTime=\(currentTime.seconds) interval=\(interval) queueSize=\(queueSize)")
#endif
        } else if frameTime.seconds >= interval {
            // 次回のためにQueueを更新
            self.prevTime = currentTime
            if let currentPersonImage = currentPersonImage {
                // カメラのバッファを保持し続けるとコマ落ちするため、描画済みの画像にして保持する
                imageQueue += [currentPersonImage.rendered() ?? currentPersonImage]
                while( imageQueue.count > queueSize ) { imageQueue.removeFirst() }
#if DEBUG
                print("[ShadowCloneDebug][Composite] enqueue frameDelta=\(frameTime.seconds) queue=\(imageQueue.count)/\(queueSize) personExtent=\(currentPersonImage.extent)")
#endif
            } else {
#if DEBUG
                print("[ShadowCloneDebug][Composite] skip enqueue: currentPersonImage is nil frameDelta=\(frameTime.seconds)")
#endif
            }
        }
    }
    
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if( isPhone ) {
            return UIInterfaceOrientationMask.init(rawValue:
                                                    UIInterfaceOrientationMask.portrait.rawValue +
                                                    UIInterfaceOrientationMask.portraitUpsideDown.rawValue)
        }
        else {
            return .all
        }
    }
}
