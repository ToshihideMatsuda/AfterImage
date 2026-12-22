//
//  VideoViewController.swift
//  AfterImage
//
//  Created by tmatsuda on 2022/09/21.
//

import Foundation
import UIKit
import AVFoundation
import AVKit
import PhotosUI

class VideoViewController:CompositImageViewController  {

    public var url:URL? = nil

    private enum ConversionState { case idle, converting, finished }
    private var conversionState      = ConversionState.idle {
        // 画面が自動ロックされると変換が失敗するため、変換中のみ自動ロックを止める
        didSet { UIApplication.shared.isIdleTimerDisabled = (conversionState == .converting) }
    }
    private var waitView: UIView?    = nil
    private var cancel               = false
    private var saveaction           = false
    private var processedVideoURL: URL? = nil

    override func viewDidLoad() {
        super.viewDidLoad()
        // 変換中にスワイプで閉じると結果が失われるため、戻るボタンからのみ閉じられるようにする
        isModalInPresentation = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        guard conversionState == .idle, let url = url else { return }
        conversionState = .converting
        let asset = AVAsset(url: url)
        let videoSize = asset.naturalSize
        self.mainVideoView?.setVideoSize(size: videoSize)
        VisionManager.shared.initClearBackground(cameraSize: videoSize )

        VisionManager.shared.applyProcessingOnVideo(videoURL: url,
                                                    { imageBuffer, currentTime, isFrameRotated in
            if self.cancel { return nil }
            let compositImage = self.createCompositImage(imageBuffer: imageBuffer, currentTime:currentTime, isFrameRotated: isFrameRotated)

            DispatchQueue.main.async {
                self.mainVideoView?.mainlayer?.contents = ciContext.createCGImage(compositImage,
                                                                                 from: CGRect(origin: CGPoint(x: 0, y: 0),
                                                                                 size: compositImage.extent.size))
            }

            return compositImage
        },
        { err, processedVideoURL in
            DispatchQueue.main.async {
                if self.cancel { return }
                self.conversionState = .finished
                self.hideWaitView()

                guard err == nil, let url = processedVideoURL else {
                    print(err?.localizedDescription ?? "")
                    self.showConversionFailedAlert()
                    return
                }
                self.processedVideoURL = url
                self.showSaveAlert()
            }
        })
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard let url = processedVideoURL else { return }
        let vc = AVPlayerViewController()
        vc.player = AVPlayer(url: url)
        let saveaction = self.saveaction

        self.superVc?.present(vc, animated: true, completion:  {
            if saveaction {
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }) { (isCompleted, error) in
                    let message = isCompleted ?
                    NSLocalizedString("[成功] フォトライブラリに撮影したビデオを保存しました", comment: "") :
                    NSLocalizedString("[失敗] ビデオの保存に失敗しました", comment:"")
                    let alert = UIAlertController(title: NSLocalizedString("お知らせ", comment: ""), message: message, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default){ _ in
                        self.dismiss(animated: true)
                        if isCompleted { requestAppStoreReview() }
                    })
                    DispatchQueue.main.async {
                        vc.present(alert, animated: true)
                    }
                }
            }
        })
    }

    @IBAction func close(_ sender: Any) {
        switch conversionState {
        case .converting:
            // 変換が完了するまで待つ（完了すると保存確認が表示される）
            showWaitView()
        case .idle, .finished:
            self.dismiss(animated: true)
        }
    }

    // MARK: 変換待ち
    private func showWaitView() {
        guard waitView == nil else { return }

        let overlay = UIView(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        overlay.accessibilityViewIsModal = true

        let indicator = UIActivityIndicatorView(style: .large)
        indicator.color = .white
        indicator.startAnimating()

        let label = UILabel()
        label.text = NSLocalizedString("ビデオを変換中です\n完了するまでお待ちください", comment: "")
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = UIFont.systemFont(ofSize: 17, weight: .medium)

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle(NSLocalizedString("キャンセル", comment: ""), for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 17)
        cancelButton.addTarget(self, action: #selector(cancelConversion), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [indicator, label, cancelButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -24),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        view.addSubview(overlay)
        waitView = overlay
    }

    private func hideWaitView() {
        waitView?.removeFromSuperview()
        waitView = nil
    }

    // 変換を中止し、保存せずにホームへ戻る
    @objc private func cancelConversion() {
        conversionState = .finished
        self.cancel = true
        VisionManager.shared.cancel = true
        self.dismiss(animated: true)
    }

    // MARK: 変換完了
    private func showConversionFailedAlert() {
        let alert = UIAlertController(title: NSLocalizedString("お知らせ", comment: ""),
                                      message: NSLocalizedString("ビデオの変換に失敗しました", comment: ""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            self.dismiss(animated: true)
        })
        self.present(alert, animated: true)
    }

    private func showSaveAlert() {
        self.cancel = true
        VisionManager.shared.cancel = true

        let alert = UIAlertController(title:NSLocalizedString("お知らせ", comment: ""),
                                      message: NSLocalizedString("ビデオの変換が完了しました\nこのビデオを保存しますか？",comment:""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("保存＆表示",comment: ""), style: .default) { _ in
            self.saveaction = true
            self.dismiss(animated: true)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("表示のみ",comment: ""), style: .default) { _ in
            self.dismiss(animated: true)
        })

        alert.addAction(UIAlertAction(title: NSLocalizedString("キャンセル",comment:""), style: .default) { _ in
            self.processedVideoURL = nil
            self.dismiss(animated: true)
        })

        self.present(alert, animated: true){
            incCntDone()
        }
    }
}
