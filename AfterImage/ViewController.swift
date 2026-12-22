//
//  ViewController.swift
//  AfterImage
//
//  Created by tmatsuda on 2022/09/20.
//

import UIKit
import PhotosUI
import AVKit
import Vision

class ViewController: UIViewController, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    public static var shared: ViewController? = nil

    @IBOutlet weak var intervalTitleLabel: UILabel!
    @IBOutlet weak var interValSlider: UISlider!
    @IBOutlet weak var intervalText: UILabel!
    @IBOutlet weak var clonesTitleLabel: UILabel!
    @IBOutlet weak var clonesSlider: UISlider!
    @IBOutlet weak var clonesText: UILabel!
    @IBOutlet weak var aiQualityLabel: UILabel!
    @IBOutlet weak var resetButton: UIButton!
    @IBOutlet weak var qualitySegment: UISegmentedControl!
    @IBOutlet weak var qualityDescriptionLabel: UILabel!
    @IBOutlet weak var settingButton: UIButton!
    @IBOutlet weak var appReviewButton: UIButton!
    @IBOutlet weak var contentContainerView: UIView!
    @IBOutlet weak var videoButtonView: UIView!
    @IBOutlet weak var cameraButtonView: UIView!
    @IBOutlet weak var settingContainerView: UIView!
    let intervalDefault:Float = 0.1
    let clonesDefault:Float = 10

    var settingCollection: [UIView] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        ViewController.shared = self
        self.interValSlider.value = intervalDefault
        self.clonesSlider.value = clonesDefault
        settingCollection = [
            resetButton,
            intervalTitleLabel, interValSlider, intervalText,
            clonesTitleLabel,   clonesSlider,   clonesText,
            aiQualityLabel, qualitySegment, qualityDescriptionLabel,
        ]
        settingCollection.forEach{ $0.isHidden = true }

        for (index, option) in qualityOptions.enumerated() {
            qualitySegment.setTitle(option.title, forSegmentAt: index)
        }
        qualitySegment.selectedSegmentIndex = 1
        chngQuality(nil)
        appReviewButton.isHidden = true

        applyModernStyling()
    }

    private func applyModernStyling() {
        view.backgroundColor = UIColor.systemGroupedBackground

        // コンテナにカード風スタイルを適用
        contentContainerView.backgroundColor = .systemBackground
        contentContainerView.layer.cornerRadius = 16
        contentContainerView.layer.shadowColor = UIColor.black.cgColor
        contentContainerView.layer.shadowOpacity = 0.08
        contentContainerView.layer.shadowOffset = CGSize(width: 0, height: 2)
        contentContainerView.layer.shadowRadius = 8

        // ボタンエリアにセパレーターラインを追加
        styleActionButton(videoButtonView)
        styleActionButton(cameraButtonView)

        // 設定エリア
        settingContainerView.backgroundColor = .systemBackground
        settingContainerView.layer.cornerRadius = 12

        // スライダーのスタイル
        let accentColor = UIColor(red: 0.0, green: 0.46, blue: 0.89, alpha: 1.0)
        interValSlider.tintColor = accentColor
        clonesSlider.tintColor = accentColor

        // AI品質セグメントのスタイル
        qualitySegment.selectedSegmentTintColor = accentColor
        qualitySegment.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
    }

    private func styleActionButton(_ buttonView: UIView) {
        buttonView.layer.cornerRadius = 12
        buttonView.backgroundColor = UIColor.systemBackground
        buttonView.layer.shadowColor = UIColor.black.cgColor
        buttonView.layer.shadowOpacity = 0.05
        buttonView.layer.shadowOffset = CGSize(width: 0, height: 1)
        buttonView.layer.shadowRadius = 4
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appReviewButton.isHidden = !appReviewShow()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appReviewButton.isHidden = !appReviewShow()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        appReviewButton.isHidden = !appReviewShow()
        fitContentToScreen()
    }

    // 画面が小さい端末（拡大表示など）では、設定が画面外にはみ出さないように全体を縮小する
    private func fitContentToScreen() {
        let topMargin: CGFloat = 40 // Storyboardの上余白
        let available = view.safeAreaLayoutGuide.layoutFrame.size
        let content = contentContainerView.bounds.size
        guard available.height > topMargin, content.width > 0, content.height > 0 else { return }

        let scale = min(1, (available.height - topMargin) / content.height, available.width / content.width)
        // 上端の位置を保ったまま縮小する
        contentContainerView.transform = CGAffineTransform(translationX: 0, y: -(1 - scale) * content.height / 2)
            .scaledBy(x: scale, y: scale)
    }

    @IBAction func tapPhotoButton(_ sender: Any?) {
        PHPhotoLibrary.requestAuthorization(for:.readWrite) { status in

            switch status {
            case .authorized:   break
            case .limited:      break
            case .restricted:   break
            case .denied, .notDetermined:
                DispatchQueue.main.async {
                    let alert = UIAlertController(title: NSLocalizedString("お知らせ", comment: ""),
                                                  message: NSLocalizedString("写真へのアクセスが許可されていません\nアクセスを許可してください", comment: ""),
                                                  preferredStyle: .alert)

                    alert.addAction(UIAlertAction(title: "OK", style: .default){ _ in
                        guard let url = URL(string:UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url, options:[:],completionHandler: nil)
                    } )
                    self.present(alert, animated: true)
                }

                return
            @unknown default:   return
            }

            self.showUI()
        }
    }

    @IBAction func tapCameraButton(_ sender: Any?) {
        var accessOK = true
        AVCaptureDevice.requestAccess(for: .video){ accessOK = accessOK && $0 }
        AVCaptureDevice.requestAccess(for: .audio){ accessOK = accessOK && $0 }
        PHPhotoLibrary.requestAuthorization(for:.readWrite) {
            if $0 == .denied { accessOK = accessOK && false }
        }

        if(accessOK == false) {
            let alert = UIAlertController(title: NSLocalizedString("お知らせ", comment: ""),
                                          message: NSLocalizedString("写真/カメラ/マイクへのアクセスが許可されていません\nアクセスを許可してください", comment:""),
                                          preferredStyle: .alert)

            alert.addAction(UIAlertAction(title: "OK", style: .default){ _ in
                guard let url = URL(string:UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url, options:[:],completionHandler: nil)
            } )
            self.present(alert, animated: true)
            return
        }


        guard let cameraVc = storyboard?.instantiateViewController(withIdentifier: "CameraViewController")  as? CameraViewController  else { return }
        cameraVc.modalPresentationStyle = .fullScreen
        cameraVc.interval  = floor(Double(self.interValSlider.value) * 10.0) / 10.0
        cameraVc.queueSize = Int(self.clonesSlider.value)

        cameraVc.superVc = self
        self.present(cameraVc, animated: true)
    }
    private func showUI() {
        DispatchQueue.main.async {
            let photoLibraryPicker = UIImagePickerController()
            photoLibraryPicker.mediaTypes = [UTType.movie.identifier]
            photoLibraryPicker.sourceType = .photoLibrary
            photoLibraryPicker.delegate = self

            self.present(photoLibraryPicker, animated: true)
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        self.dismiss(animated: true, completion: nil)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
        guard let url = info[UIImagePickerController.InfoKey.mediaURL] as? URL else { return }

        guard let videoVc = storyboard?.instantiateViewController(withIdentifier: "VideoViewController") as? VideoViewController else { return }
        videoVc.url = url
        videoVc.superVc = self
        videoVc.interval  = floor(Double(self.interValSlider.value) * 10.0) / 10.0
        videoVc.queueSize = Int(self.clonesSlider.value)

        picker.dismiss(animated: true) {
            self.present(videoVc, animated: true)
        }

     }
    @IBAction func chngIntervalSecond(_ sender: Any?) {
        let val = floor(Double(self.interValSlider.value) * 10.0) / 10.0
        self.intervalText.text = "\(val)s"
    }
    @IBAction func chngClones(_ sender: Any?) {
        self.clonesText.text = "\(Int(self.clonesSlider.value))"
    }

    private var hidden = true
    @IBAction func onSettingTap(_ sender: Any) {
        hidden.toggle()
        self.settingButton.isSelected = !hidden
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseInOut) {
            self.settingCollection.forEach { $0.isHidden = self.hidden }
            self.settingCollection.forEach { $0.alpha = self.hidden ? 0 : 1 }
            self.view.layoutIfNeeded()
        }
    }

    @IBAction func onReset(_ sender: Any) {
        self.interValSlider.value = intervalDefault
        self.clonesSlider.value = clonesDefault
        self.chngIntervalSecond(nil)
        self.chngClones(nil)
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

    // 左から「速い → きれい」の順（セグメントの並びと一致させる）
    private let qualityOptions: [(title: String, description: String, level: VNGeneratePersonSegmentationRequest.QualityLevel)] = [
        (NSLocalizedString("速い", comment: ""),
         NSLocalizedString("処理が最も速く終わります。人物の輪郭は粗くなります。", comment: ""),
         .fast),
        (NSLocalizedString("標準", comment: ""),
         NSLocalizedString("速さときれいさのバランスが取れた、おすすめの設定です。", comment: ""),
         .balanced),
        (NSLocalizedString("きれい", comment: ""),
         NSLocalizedString("人物の輪郭を最もきれいに切り抜きます。処理に時間がかかります。", comment: ""),
         .accurate),
    ]

    @IBAction func chngQuality(_ sender: Any?) {
        let option = qualityOptions[qualitySegment.selectedSegmentIndex]
        qualityDescriptionLabel.text = option.description
        VisionManager.shared.setQualityLevel(option.level)
    }

    @IBAction func tapAppReview(_ sender: Any) {
        reviewRequest()
    }

}
