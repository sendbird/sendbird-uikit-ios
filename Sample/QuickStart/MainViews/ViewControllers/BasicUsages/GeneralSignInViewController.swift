//
//  GeneralSignInViewController.swift
//  QuickStart
//
//  Created by Jed Gyeong on 4/25/24.
//  Copyright © 2024 SendBird, Inc. All rights reserved.
//

import UIKit
import SendbirdChatSDK

final class GeneralSignInViewController: UIViewController {
    @IBOutlet weak var applicationIdTextField: UITextField!
    @IBOutlet weak var userIdTextField: UITextField!
    @IBOutlet weak var accessTokenTextField: UITextField!
    @IBOutlet weak var nicknameTextField: UITextField!
    @IBOutlet weak var signInButton: UIButton!
    @IBOutlet weak var loadingIndicator: UIActivityIndicatorView!
    @IBOutlet weak var titleLabel: UILabel!
    @IBOutlet weak var regionTextField: UITextField!
    @IBOutlet weak var regionSelectionView: UIView!
    @IBOutlet weak var regionContainerView: UIView!
    @IBOutlet weak var regionContainerTopMarginView: UIView!
    
    @IBOutlet weak var versionLabel: UILabel!
    
    var sampleAppType: SampleAppType = .basicUsage
    
    #if INSPECTION || REGION_SELECTION
    var region: Region = .production
    #endif
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        
        self.nicknameTextField.text = UserDefaults.loadNickname(type: self.sampleAppType)
        
        #if INSPECTION
        AppDelegate.bringInspectionViewToFront()
        #endif
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        
        let signedApp = UserDefaults.loadSignedInSampleApp()
        if signedApp != .none {
            self.signIn()
        }
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        let tap = UITapGestureRecognizer(target: self, action: #selector(touchView(_:)))
        self.view.addGestureRecognizer(tap)
        
        switch self.sampleAppType {
        case .basicUsage:
            self.titleLabel.text = "Basic Usages"
        case .chatBot:
            self.titleLabel.text = "Talk to an AI Chatbot"
        case .customSample:
            self.titleLabel.text = "Customization samples"
        default:
            break
        }
        
        signInButton.layer.cornerRadius = ViewController.CornerRadius.small.rawValue
        [applicationIdTextField, userIdTextField, accessTokenTextField, nicknameTextField, regionTextField].forEach {
            guard let textField = $0 else { return }
            let paddingView = UIView(frame: CGRect(
                x: 0,
                y: 0,
                width: 16,
                height: textField.frame.size.height)
            )
            textField.leftView = paddingView
            textField.delegate = self
            textField.leftViewMode = .always
            textField.layer.borderWidth = 1
            textField.layer.cornerRadius = 4
            textField.layer.borderColor = #colorLiteral(red: 0, green: 0, blue: 0, alpha: 0)
            textField.tintColor = #colorLiteral(red: 0.4666666667, green: 0.337254902, blue: 0.8549019608, alpha: 1)
        }
        
        self.applicationIdTextField.text = UserDefaults.loadAppId(type: self.sampleAppType)
        self.userIdTextField.text = UserDefaults.loadUserId(type: self.sampleAppType)
        self.nicknameTextField.text = UserDefaults.loadNickname(type: self.sampleAppType)
        
        #if INSPECTION || REGION_SELECTION
        self.setupRegionSelectionView()
        #endif
        
        self.setupVersion()
    }
    
    @objc
    func touchView(_ sender: Any) {
        self.view.endEditing(true)
    }
    
    @IBAction func clickSelectSampleAppsButton(_ sender: Any) {
        self.navigationController?.popViewController(animated: true)
    }
    
    @IBAction func clickSignInButton(_ sender: Any) {
        self.signIn()
    }
    
    func signIn() {
        self.view.isUserInteractionEnabled = false
        loadingIndicator.isHidden = false
        loadingIndicator.startAnimating()
        
        let appId = applicationIdTextField.text ?? ""
        let userId = userIdTextField.text ?? ""
        let nickname = nicknameTextField.text ?? ""

        guard !appId.isEmpty else {
            applicationIdTextField.shake()
            applicationIdTextField.becomeFirstResponder()
            loadingIndicator.stopAnimating()
            view.isUserInteractionEnabled = true
            return
        }
        
        guard !userId.isEmpty else {
            userIdTextField.shake()
            userIdTextField.becomeFirstResponder()
            loadingIndicator.stopAnimating()
            view.isUserInteractionEnabled = true
            return
        }
        
        guard !nickname.isEmpty else {
            nicknameTextField.shake()
            nicknameTextField.becomeFirstResponder()
            loadingIndicator.stopAnimating()
            view.isUserInteractionEnabled = true
            return
        }
        
        SBUGlobals.currentUser = SBUUser(
            userId: userId,
            nickname: nickname
        )
        
        // The sample passes the access token to the SDK and does not store it. In production, get the token from
        // your own server, which issues it with the Platform API. Never put a Platform API token in the app.
        let token = (accessTokenTextField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        SBUGlobals.accessToken = token.isEmpty ? nil : token
        
        #if INSPECTION || REGION_SELECTION
        let region = UserDefaults.loadRegion(type: self.sampleAppType)
        SBUGlobals.apiHost = region.apiHost(appId: appId)
        SBUGlobals.wsHost = region.wsHost(appId: appId)
        #endif

        SendbirdUI.initialize(
            applicationId: appId,
            initParamsBuilder: { params in
            params?.isLocalCachingEnabled = true
        },
            migrationHandler: {

        },
            completionHandler: { error in
            SendbirdUI.connect { [weak self] user, error in
                guard let self = self else { return }
                
                self.loadingIndicator.stopAnimating()
                self.view.isUserInteractionEnabled = true
                
                if let user = user {
                    self.accessTokenTextField.text = nil
                    self.saveSignInfo(
                        appId: appId,
                        userId: userId,
                        nickname: nickname
                    )
                    UserDefaults.updateSignedSampleApp(type: self.sampleAppType)
                    SBUGlobals.currentUser = SBUUser(user: user)
                    print("SendbirdUIKit.connect: \(user)")

                    self.openViewController()
                } else {
                    self.showErrorAlert(title: "Sign-in failed", error: error)
                }
            }
        })
    }
    
    func saveSignInfo(appId: String, userId: String, nickname: String) {
        UserDefaults.saveAppId(type: self.sampleAppType, appId: appId)
        UserDefaults.saveUserId(type: self.sampleAppType, userId: userId)
        UserDefaults.saveNickname(type: self.sampleAppType, nickname: nickname)

        #if INSPECTION || REGION_SELECTION
        UserDefaults.saveAppId(type: self.sampleAppType, region: self.region, appId: appId)
        #endif
    }
    
    func openViewController() {
        switch self.sampleAppType {
        case .customSample:
            self.moveToCustomSamples()
        default:
            let basicVC = BasicUsagesViewController()
            basicVC.sampleAppType = self.sampleAppType
            self.navigationController?.pushViewController(basicVC, animated: true)
        }
    }
    
    func moveToCustomSamples() {
        SBUTheme.set(theme: .light)
        let mainVC = CustomBaseViewController(style: .grouped)
        let naviVC = UINavigationController(rootViewController: mainVC)
        naviVC.modalPresentationStyle = .fullScreen
        present(naviVC, animated: true)
    }
    
    func setupVersion() {
        let coreVersion: String = SendbirdChat.getSDKVersion()
        var uikitVersion: String {
            if SendbirdUI.shortVersion == "3.27.5" {
                let bundle = Bundle(identifier: "com.sendbird.uikit.sample")
                return "\(bundle?.infoDictionary?["CFBundleShortVersionString"] ?? "")"
            } else if SendbirdUI.shortVersion == "0.0.0" {
                guard let dictionary = Bundle.main.infoDictionary,
                      let appVersion = dictionary["CFBundleShortVersionString"] as? String,
                      let build = dictionary["CFBundleVersion"] as? String else {return ""}
                return "\(appVersion)(\(build))"
            } else {
                return SendbirdUI.shortVersion
            }
        }
        versionLabel.text = "UIKit v\(uikitVersion)\tSDK v\(coreVersion)"
    }
}

extension GeneralSignInViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

extension UIViewController {
    func showErrorAlert(title: String, error: SBError?) {
        let alert = UIAlertController(
            title: title,
            message: error.map { "\($0.localizedDescription) (\($0.code))" },
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// The scroll view of the sign-in screens. Keeps the text field that is being edited above the keyboard.
final class SignInScrollView: UIScrollView {
    override func awakeFromNib() {
        super.awakeFromNib()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let window = window,
              let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }

        let keyboardTop = window.convert(keyboardFrame, from: window.screen.coordinateSpace).minY
        let coveredHeight = max(0, convert(bounds, to: window).maxY - keyboardTop)
        contentInset.bottom = coveredHeight
        verticalScrollIndicatorInsets.bottom = coveredHeight

        if coveredHeight > 0, let textField = firstResponder(in: self) {
            scrollRectToVisible(textField.convert(textField.bounds, to: self), animated: true)
        }
    }

    private func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        return view.subviews.lazy.compactMap { self.firstResponder(in: $0) }.first
    }
}
