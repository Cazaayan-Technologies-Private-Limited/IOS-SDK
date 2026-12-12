//
//  UPIVC.swift
//  HemSdkQuickKyc
//
//  Created by Manas Datta on 14/05/26.
//

import UIKit

/// Bank values taken from the RPD 000002 response (plain strings → safe to pass into @Sendable closures)
struct RPDBankDetails: Sendable {
    let bankName: String
    let micrCode: String
    let ifscCode: String
    let branchName: String
    let bankBranchAddress: String
    let isPennyDrop: String
    let upiId: String
    let bankAccountNumber: String
}

class UPIVC: UIViewController {
    
    @IBOutlet weak var gpayView: UIView!
    @IBOutlet weak var addBankBtn: UIButton!
    @IBOutlet weak var upiBtn: UIButton!
    @IBOutlet weak var payButton: UIButton!
    @IBOutlet weak var upiLabel: UILabel!
    @IBOutlet weak var fasterBtn: UIButton!
    @IBOutlet weak var upiDetailsHeight: NSLayoutConstraint!
    @IBOutlet weak var continueBtn: UIButton!
    @IBOutlet weak var cams: UIButton!
    
    var fetchedUserId: String?
    var fetchedSessionID: String?
    var mobiledecodeArray: String?
    var panNo: String?
    var regId: String?
    var upiLink: String?
    var isUpiChecked = true
    var reversePennyDropTxnId: String?
    var reversePennyDropId: String?
    var PanNo: String?
    var RegId: String?
    var decodeArray: String?
    var CAMSfipid: String?
    
    var isDerivative: String?
    var consent: String?
    var camsClickCount: String?
    var isGetDocumentsFromCAMS: String?
    var isPennyDropSixth: String?
    var PANName: String?
    var EmailId: String?
    var clienttrnxid: String?
    /// ISCAMS from the last GetActiveApplicationCL (used after RPD name-mismatch save)
    var isCAMSFlag: String?

    // ⚠️ TEMPORARY DEBUG – set to false (or remove) before release.
    // Shows a "DEBUG" popup with what happened after RPD 000002 → Proceed (for real-device testing without Xcode).
    private let rpdDebugPopup = false
    private var rpdDebugLines: [String] = []
    private var rpdDebugAwaitingRefresh = false

    /// true after RPD name-mismatch → Proceed → save 000000: the next GetActiveApplicationCL result
    /// continues automatically (open CAMS if needed, otherwise Personal Info) – no extra button tap.
    private var autoContinueAfterMismatch = false
    
    /// Set to "Rejection" when opened from RejectionVC (Bank Details → RECTIFY)
    var rejection: String?
    weak var delegate: ReloadPageDelegate?
    private var isRejectionFlow: Bool { rejection == "Rejection" }
    
    /// true while ValidateIsReversePennyDropDone is running (prevents a double call)
    private var isValidatingRPD = false

    /// RPD "not ready yet" (ValidateIsReversePennyDropDone → 000001): check again every 5 s, up to 6 times
    private var rpdPendingAttempts = 0
    private let rpdPendingMaxAttempts = 6
    private let rpdPendingDelay: TimeInterval = 5
    /// true while waiting for the next automatic re-check (prevents a double call on app return)
    private var isRPDRecheckScheduled = false
    
    /// Message shown when the ₹1 UPI verification (reverse penny drop) did not succeed
    private let rpdFailedMessage = "Bank verification through UPI was not successful. Please try again, or choose \"Add Bank Manually\" to continue."
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        //        gpayView.layer.cornerRadius = 10
        //        gpayView.layer.borderWidth = 1
        //        gpayView.layer.borderColor = UIColor.appBorder.cgColor
        
        navigationItem.hidesBackButton = true
        view.backgroundColor = .appBackground
        addBankBtn.layer.cornerRadius = 10
        addBankBtn.layer.borderWidth = 0.0
        addBankBtn.layer.borderColor = UIColor.appBorder.cgColor
        
        upiBtn.isSelected = true
        upiBtn.setImage(UIImage(systemName: "circle.inset.filled"), for: .normal)
        //payButton.backgroundColor = .documentBackground
        payButton.layer.cornerRadius = 10
        //        payButton.isHidden = true
        //        upiLabel.isHidden = true
        
        addBankBtn.layer.cornerRadius = 20
        fasterBtn.layer.cornerRadius = 10
        
        cams.backgroundColor = .appPrimary
        cams.layer.cornerRadius = 10
        cams.isHidden = true // Initially hidden
        
        isUpiChecked = false
        //gpayView.isHidden = true
      //  upiDetailsHeight.constant = 0
        continueBtn.isHidden = true
        
        CoreDataHelper.fetchUserId(entityName: "MobileUser") { [weak self] userId, sessionID , decodeByteArrayString in
            guard let self = self else { return }
            
            if let userId = userId, let sessionID = sessionID {
                self.fetchedUserId = userId
                self.fetchedSessionID = sessionID
                self.decodeArray = decodeByteArrayString
                // Token regeneration reads mobiledecodeArray – make sure it is set
                if (self.mobiledecodeArray ?? "").isEmpty { self.mobiledecodeArray = decodeByteArrayString }
                print("UserID: \(userId), SessionID: \(sessionID)")
                SIXTHAPI(userID: fetchedUserId ?? "")
            } else {
                print("No UserID or SessionID found.")
                self.showBankAlert(message: "Your session details could not be found. Please log in again." + self.bankRef("UPIVC", "Session"))
            }
        }
        continueBtn.layer.cornerRadius = 10
        
        NotificationCenter.default.addObserver(
             self,
             selector: #selector(appBecameActive),
             name: UIApplication.didBecomeActiveNotification,
             object: nil
         )
        
        let text = "We'll debit ₹ 1 from your account to verify the details. We'll refund this once the verification is complited. Please ensure you have UPI apps installed."

        let attributedString = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: 14)
            ]
        )

        if let range = text.range(of: "Please ensure you have UPI apps installed.") {
            let nsRange = NSRange(range, in: text)
            attributedString.addAttribute(
                .font,
                value: UIFont.boldSystemFont(ofSize: 14),
                range: nsRange
            )
        }

        upiLabel.attributedText = attributedString
    }
    
    @objc func appBecameActive() {
        print("🔄 App became active - User returned from UPI app")
        print("📊 reversePennyDropTxnId: \(reversePennyDropTxnId ?? "nil")")
        print("📊 reversePennyDropId: \(reversePennyDropId ?? "nil")")
        print("📊 upiLink: \(upiLink ?? "nil")")
        
        // Check if we have a pending payment to verify
        if let upiLink = upiLink, !upiLink.isEmpty {
            guard !isValidatingRPD else {
                print("⏳ RPD validation already running – skipped")
                return
            }
            guard !isRPDRecheckScheduled else {
                print("⏳ RPD re-check already scheduled – skipped")
                return
            }
            print("✅ Pending payment detected, validating...")
            // Directly call startUpi to validate payment
            startUpi()
        } else {
            print("❌ No pending payment detected")
        }
    }
    // Don't forget to remove observer when view is deallocated
    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    
    @IBAction func camsBtn(_ sender: UIButton) {
        redirectCams()
    }
    
    @IBAction func addBankBtn(_ sender: UIButton) {
        let storyboard = UIStoryboard(name: "Bank", bundle: Bundle.module)
        let vc = storyboard.instantiateViewController(identifier: "BankVC") as! BankVC
        let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
        let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : (self.PanNo ?? self.panNo)
        let regId = UserDefaults.standard.string(forKey: "RegId")
        let regIdFinal = (regId?.isEmpty == false) ? regId : (self.RegId ?? self.regId)
        vc.panNo = finalPAN
        vc.regId = regIdFinal
        if isRejectionFlow {
            // Manual bank entry in rejection mode → BankVC saves and returns to RejectionVC
            vc.rejection = "Rejection"
            vc.delegate = delegate
        }
        self.navigationController?.pushViewController(vc, animated: true)
    }
    
    @IBAction func backBtn(_ sender: UIButton) {
        if isRejectionFlow {
            // Opened from the Rejection screen → go back there
            popToRejectionScreen()
            return
        }
        let storyboard = UIStoryboard(name: "TradingandDemat", bundle: Bundle.module)
        let vc = storyboard.instantiateViewController(identifier: "TradingandDematVC") as! TradingandDematVC
        let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
        let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
        
        let regId = UserDefaults.standard.string(forKey: "RegId")
        let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
        
        vc.panNo = finalPAN
        vc.regId = regIdFinal
        self.navigationController?.pushViewController(vc, animated: true)
    }
    
    
    @IBAction func payButton(_ sender: UIButton) {
        getUpiDetails()
    }
    
    @IBAction func upiBtnTapped(_ sender: UIButton) {
//        isUpiChecked.toggle()
//        
//        if isUpiChecked {
//            gpayView.isHidden = false
//            upiDetailsHeight.constant = 170
//        } else {
//            gpayView.isHidden = true
//            upiDetailsHeight.constant = 0
//        }
//        
//        let imageName = isUpiChecked ? "circle.inset.filled" : "circle"
//        sender.setImage(UIImage(systemName: imageName), for: .normal)
//        
//        UIView.animate(withDuration: 0.3) {
//            self.view.layoutIfNeeded()
//        }
    }
    
    @IBAction func continueBtnTapped(_ sender: UIButton) {
        switch sender.tag {
            
        case 1:
            // Approved -> Other Page
            
                let storyboard = UIStoryboard(name: "OtherDetails", bundle: Bundle.module)
                let vc = storyboard.instantiateViewController(identifier: "OtherDetailsVC") as! OtherDetailsVC
                let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
                let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
                
                let regId = UserDefaults.standard.string(forKey: "RegId")
                let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
                
                vc.panNo = finalPAN
                vc.regId = regIdFinal
                self.navigationController?.pushViewController(vc, animated: true)
            
            
        case 2:
            // Rejected + ClickCount = 1 -> Bank Page
            let storyboard = UIStoryboard(name: "Bank", bundle: Bundle.module)
            let vc = storyboard.instantiateViewController(identifier: "BankVC") as! BankVC
            self.navigationController?.pushViewController(vc, animated: true)
            
        case 3:
            // Rejected + ClickCount = 2 -> Other Page
            let storyboard = UIStoryboard(name: "OtherDetails", bundle: Bundle.module)
                           let vc = storyboard.instantiateViewController(identifier: "OtherDetailsVC") as! OtherDetailsVC
                           let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
                           let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
                           
                           let regId = UserDefaults.standard.string(forKey: "RegId")
                           let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
                           
                           vc.panNo = finalPAN
                           vc.regId = regIdFinal
                           self.navigationController?.pushViewController(vc, animated: true)
            
        default:
            break
        }
        
    }
    
    private func fetchUserId() {
        CoreDataHelper.fetchUserId(entityName: "MobileUser") { [weak self] userId, sessionID , decodeByteArrayString in
            guard let self = self else { return }
            
            if let userId = userId, let sessionID = sessionID {
                self.fetchedUserId = userId
                self.fetchedSessionID = sessionID
                self.mobiledecodeArray = decodeByteArrayString
                print("UserID: \(userId), SessionID: \(sessionID)")
                self.getUpiDetails()
            } else {
                print("No UserID or SessionID found.")
                self.showBankAlert(message: "Your session details could not be found. Please log in again." + self.bankRef("UPIVC", "Session"))
            }
        }
    }
    
    func getUpiDetails(){
        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { [self] tokenId in
            guard let tokenId = tokenId else {
                CoreDataHelper.generateToken(
                    decodeByteArrayToString: self.mobiledecodeArray ?? "",
                    USERID: self.fetchedUserId ?? "",
                    SessionId: self.fetchedSessionID ?? "",
                    entityName: "TokenMobile", deviceType: "W",
                    in: self.view
                ) { success in
                    if success {
                        self.getUpiDetails()
                    } else {
                        self.showBankTokenError(api: #function)
                    }
                }
                return
            }
            
            let parameters: [String: Any?] = [
                "PANNo": panNo,
                "RegId": regId,
                "UserId": fetchedUserId,
                "SessionId": fetchedSessionID,
                "Token": tokenId
            ]
            print("📤 RequestToReversePennyDrop Parameters: \(parameters)")
            
            let Url = "PennyDrop/RequestToReversePennyDrop"
            
            apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
                switch result {
                case .success(let jsonResponse):
                    print("✅ RequestToReversePennyDrop Response: \(jsonResponse)")
                    if let errorCode = jsonResponse["ErrorCode"] as? String {
                        switch errorCode {
                        case "000000":
                            // Store the values
                            self.reversePennyDropTxnId = jsonResponse["transactionid"] as? String
                            self.reversePennyDropId = jsonResponse["Id"] as? String
                            
                            print("✅ Stored TxnId: \(self.reversePennyDropTxnId ?? "nil")")
                            print("✅ Stored Id: \(self.reversePennyDropId ?? "nil")")
                            
                            // Without the transaction id the RPD result can never be validated
                            if (self.reversePennyDropTxnId ?? "").isEmpty {
                                self.showBankMissingData(jsonResponse, api: "RequestToReversePennyDrop", field: "transactionid")
                                return
                            }
                            
                            DispatchQueue.main.async {
                                if let upiLink = jsonResponse["UpiLink"] as? String {
                                    print("UPI LINK = \(upiLink)")
                                    
                                    // Store the UPI link for verification when user returns
                                    self.upiLink = upiLink
                                    
                                    if upiLink.lowercased().hasPrefix("upi://") {
                                        self.openUPIApps(upiLink: upiLink)
                                    } else {
                                        self.showAlert(
                                            title: "Invalid UPI Link",
                                            message: "Received invalid UPI URL from server." + self.bankRef("RequestToReversePennyDrop", "UpiLink")
                                        )
                                    }
                                } else {
                                    // Success code but no UpiLink in the response
                                    self.showBankMissingData(jsonResponse, api: "RequestToReversePennyDrop", field: "UpiLink")
                                }
                            }
                        default:
                            self.showBankApiError(jsonResponse, api: "RequestToReversePennyDrop")
                        }
                    } else {
                        self.showBankMissingCode(jsonResponse, api: "RequestToReversePennyDrop")
                    }
                case .failure(let error):
                    self.showBankNetworkError(error, api: "RequestToReversePennyDrop")
                }
            }
        }
    }
    
    func startUpi(){
        
        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { [self] tokenId in
            guard let tokenId = tokenId else {
                // Handle the case where no tokens are available
                CoreDataHelper.generateToken(
                    decodeByteArrayToString: self
                        .mobiledecodeArray ?? "",
                    USERID: self.fetchedUserId ?? "",
                    SessionId: self.fetchedSessionID ?? "",
                    entityName: "TokenMobile", deviceType: "W",
                    in: self.view
                ) { success in
                    if success {
                        // Retry SIXTHAPI after token regeneration
                        self.startUpi()
                    } else {
                        self.showBankTokenError(api: #function)
                    }
                }
                print("No tokens available. Please reload the tokens.")
                return
            }
            let parameters: [String: Any?] = [
                "PANNo": panNo,
                "RegId": regId,
                "UserId": fetchedUserId,
                "SessionId": fetchedSessionID,
                "Token": tokenId,
                "TxnId": reversePennyDropTxnId ?? "",
                "Id": reversePennyDropId ?? "",
                "Status": nil,
                "IsPennyDrop": nil,
                "Remark": nil
            ]
            print(parameters)
            let Url = "PennyDrop/ValidateIsReversePennyDropDone"
            self.isValidatingRPD = true
            
            apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
                self.isValidatingRPD = false
                switch result {
                case .success(let jsonResponse):
                    print("ValidateIsReversePennyDropDone Response: \(jsonResponse)")
                    // Final answer (anything except 000001) → reset the "not ready yet" counter
                    if (jsonResponse["ErrorCode"] as? String) != "000001" {
                        self.rpdPendingAttempts = 0
                    }
                    if let errorCode = jsonResponse["ErrorCode"] as? String {
                        switch errorCode {
                        case "000000":
                            print("ValidateIsReversePennyDropDone success: \(errorCode)")
                            DispatchQueue.main.async {
                                   if self.isRejectionFlow {
                                       // UPI verification done → back to Rejection list (it refreshes)
                                       self.upiLink = nil
                                       self.delegate?.reloadPageData()
                                       self.popToRejectionScreen()
                                       return
                                   }

                                   // Refresh latest status from API.
                                   // afterRPD: true → if the bank is still not APPROVED, tell the user.
                                   self.upiLink = nil
                                   self.SIXTHAPI(userID: self.fetchedUserId ?? "", afterRPD: true)
                               }
                        case "000001":
                            // Not ready yet (bank / NPCI still confirming) → check again shortly
                            DispatchQueue.main.async {
                                self.handleRPDPending(jsonResponse)
                            }
                        case "000002":
                            // Penny drop done but name mismatch → ask user: Cancel / Proceed
                            print("⚠️ RPD 000002 (name mismatch): \(jsonResponse)")
                            self.upiLink = nil
                            self.enableBankOptions()
                            DispatchQueue.main.async {
                                self.showRPDNameMismatchAlert(jsonResponse)
                            }
                        default:
                            // RPD failed / not done → clear the pending link (so it is not re-checked
                            // on every app switch), re-enable the options and show the reason.
                            self.upiLink = nil
                            self.enableBankOptions()
                            self.showBankApiError(jsonResponse, api: "ValidateIsReversePennyDropDone", fallback: self.rpdFailedMessage)
                        }
                    } else {
                        self.upiLink = nil
                        self.enableBankOptions()
                        self.showBankMissingCode(jsonResponse, api: "ValidateIsReversePennyDropDone")
                    }
                case .failure(let error):
                    self.showBankNetworkError(error, api: "ValidateIsReversePennyDropDone")
                }
            }
        }
    }
 
    func SIXTHAPI(userID:String, afterRPD: Bool = false){
            CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { tokenId in
                guard let tokenId = tokenId else {
                    CoreDataHelper.generateToken(
                        decodeByteArrayToString: self.mobiledecodeArray ?? "",
                        USERID: self.fetchedUserId ?? "",
                        SessionId: self.fetchedSessionID ?? "",
                        entityName: "TokenMobile", deviceType: "W", in: self.view
                    ) { success in
                        if success {
                            self.SIXTHAPI(userID: userID, afterRPD: afterRPD)
                        } else {
                            self.showBankTokenError(api: #function)
                        }
                    }
                    return
                }
                
                let parameters: [String: Any] = [
                    "UserId": self.fetchedUserId ?? "",
                    "TokenId": tokenId
                ]
                print("GetActiveApplicationCL\(parameters)")
                let sixthUrl = "ActiveApplication/GetActiveApplicationCL"
                
                apiCall(url: sixthUrl, method: "POST", parameters: parameters, view: self.view, loaderText: "Kindly wait we are fetching your details...") { result in
                    switch result {
                    case .success(let jsonResponse):
                        print("GetActiveApplicationCL: \(jsonResponse)")
                        if afterRPD {
                            print("🔎 [RPD] status after verification – BankDpTradStatus: \(jsonResponse["BankDpTradStatus"] as? String ?? "nil"), IsPennyDrop: \(jsonResponse["IsPennyDrop"] as? String ?? "nil")")
                        }
                        
                        let bankDpTradStatus = jsonResponse["BankDpTradStatus"] as? String ?? ""
                        self.isDerivative = jsonResponse["IsDerivative"] as? String ?? ""
                        self.camsClickCount = jsonResponse["CAMSClickCount"] as? String ?? ""
                        let isCAMS = jsonResponse["ISCAMS"] as? String ?? ""
                        self.isCAMSFlag = isCAMS
                        self.consent = jsonResponse["IsConsentSubmitted"] as? String
                        self.isGetDocumentsFromCAMS = jsonResponse["IsGetDocumentsFromCAMS"] as? String
                        self.isPennyDropSixth = jsonResponse["IsPennyDrop"] as? String ?? ""
                        self.CAMSfipid = jsonResponse["CAMSBankNameForfipid"] as? String
                        self.PANName = jsonResponse["PANName"] as? String
                        self.EmailId = jsonResponse["EmailId"] as? String
                        
                        if let errorCode = jsonResponse["ErrorCode"] as? String {
                            switch errorCode {
                            case "999992":
                                DispatchQueue.main.async {
                                    CoreDataHelper.deleteAllTokens(entityName: "TokenMobile")
                                    print("All TokenMobile entries deleted due to error code 999992")
                                    // Use the loaded UserId – the userID parameter can be empty
                                    let retryUserId = (self.fetchedUserId?.isEmpty == false) ? (self.fetchedUserId ?? userID) : userID
                                    CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: retryUserId, SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "W",in: self.view) { success in
                                        if success {
                                            self.SIXTHAPI(userID: retryUserId, afterRPD: afterRPD)
                                        } else {
                                            self.showBankTokenError(api: #function)
                                        }
                                    }
                                }
                                
                            case "000000":
                                DispatchQueue.main.async {
                                    // Update CAMS button visibility based on isDerivative
                                    self.updateCAMSButtonVisibility()
                                    
                                    self.continueBtn.isHidden = true
                                    
                                    // Rejection flow: bank status is REJECTED on purpose –
                                    // keep UPI and "Add Bank Manually" enabled so the user can rectify.
                                    if self.isRejectionFlow { return }
                                    
                                    // Case 1: PAGE PENDING
                                    if bankDpTradStatus.uppercased() == "PAGE PENDING" {
                                        self.continueBtn.isHidden = true
                                    }
                                    // Case 2: APPROVED
                                    else if bankDpTradStatus.uppercased() == "APPROVED" {
                                        self.addBankBtn.isEnabled = false
                                        self.payButton.isEnabled = false
                                        self.showAddBankManuallySelected()
                                        self.continueBtn.isHidden = false
                                        self.continueBtn.tag = 1
                                    }
                                    // Case 3: REJECTED + Derivative Y + CAMS Y + ClickCount 1
                                    else if bankDpTradStatus.uppercased() == "REJECTED",
                                            self.isDerivative?.uppercased() == "Y",
                                            isCAMS.uppercased() == "Y",
                                            self.camsClickCount == "1" {
                                        self.addBankBtn.isEnabled = false
                                        self.payButton.isEnabled = false
                                        self.showAddBankManuallySelected()
                                        self.continueBtn.isHidden = false
                                        self.continueBtn.tag = 2
                                    }
                                    // Case 4: REJECTED + Derivative Y + CAMS Y + ClickCount 2
                                    else if bankDpTradStatus.uppercased() == "REJECTED",
                                            self.isDerivative?.uppercased() == "Y",
                                            isCAMS.uppercased() == "Y",
                                            self.camsClickCount == "2" {
                                        self.addBankBtn.isEnabled = false
                                        self.payButton.isEnabled = false
                                        self.showAddBankManuallySelected()
                                        self.continueBtn.isHidden = false
                                        self.continueBtn.tag = 3
                                    }
                                    
                                    // Came back from the UPI app and the bank is still not approved
                                    // → RPD did not succeed. Earlier nothing was shown here.
                                    if afterRPD && bankDpTradStatus.uppercased() != "APPROVED" {
                                        if !self.continueBtn.isHidden {
                                            // CAMS cases: options are locked, Continue is the way forward
                                            self.showBankAlert(message: "Bank verification through UPI was not successful. Please tap Continue to proceed." + self.bankRef("RPD", "BankDpTradStatus \(bankDpTradStatus.isEmpty ? "empty" : bankDpTradStatus)"))
                                        } else {
                                            self.enableBankOptions()
                                            self.showBankAlert(message: self.rpdFailedMessage + self.bankRef("RPD", "BankDpTradStatus \(bankDpTradStatus.isEmpty ? "empty" : bankDpTradStatus)"))
                                        }
                                    }
                                    // TEMP DEBUG: result of the refresh after RPD 000002 → Proceed → save
                                    if self.rpdDebugAwaitingRefresh {
                                        self.rpdDebugAwaitingRefresh = false
                                        self.rpdDebugAdd("Refresh GetActiveApplicationCL: 000000")
                                        self.rpdDebugAdd("BankDpTradStatus: \(bankDpTradStatus.isEmpty ? "empty" : bankDpTradStatus)")
                                        self.rpdDebugAdd("IsDerivative: \(self.isDerivative ?? "nil"), ISCAMS: \(isCAMS)")
                                        self.rpdDebugAdd("IsConsentSubmitted: \(self.consent ?? "nil"), CAMSClickCount: \(self.camsClickCount ?? "nil")")
                                        self.rpdDebugAdd("IsPennyDrop: \(self.isPennyDropSixth ?? "nil")")
                                        self.rpdDebugAdd("CAMS button hidden: \(self.cams?.isHidden ?? true)")
                                        self.rpdDebugAdd("Bottom button hidden: \(self.continueBtn.isHidden), tag: \(self.continueBtn.tag)")
                                        if !self.autoContinueAfterMismatch {
                                            self.rpdDebugShow()
                                        }
                                    }
                                    // RPD name mismatch → Proceed → saved: continue automatically
                                    if self.autoContinueAfterMismatch {
                                        self.autoContinueAfterMismatch = false
                                        let openCams = !(self.cams?.isHidden ?? true)
                                        print("➡️ After mismatch save → \(openCams ? "open CAMS" : "Personal Info") (auto)")
                                        self.rpdDebugAdd("Auto: \(openCams ? "open CAMS" : "Personal Info")")
                                        self.rpdDebugShow {
                                            if openCams {
                                                self.redirectCams()
                                            } else {
                                                self.goToPersonalInfo()
                                            }
                                        }
                                    }
                                }
                                
                            default:
                                if self.autoContinueAfterMismatch { self.enableBankOptions() }
                                self.autoContinueAfterMismatch = false
                                self.showBankApiError(jsonResponse, api: "GetActiveApplicationCL")
                                if self.rpdDebugAwaitingRefresh {
                                    self.rpdDebugAwaitingRefresh = false
                                    self.rpdDebugAdd("Refresh GetActiveApplicationCL error: \(errorCode)")
                                    self.rpdDebugShow()
                                }
                            }
                        } else {
                            self.showBankMissingCode(jsonResponse, api: "GetActiveApplicationCL")
                        }
                    case .failure(let error):
                        if self.autoContinueAfterMismatch { self.enableBankOptions() }
                        self.autoContinueAfterMismatch = false
                        self.showBankNetworkError(error, api: "GetActiveApplicationCL")
                        if self.rpdDebugAwaitingRefresh {
                            self.rpdDebugAwaitingRefresh = false
                            self.rpdDebugAdd("Refresh GetActiveApplicationCL network error: \(error.localizedDescription)")
                            self.rpdDebugShow()
                        }
                    }
                }
            }
        }
    
    func updateCAMSButtonVisibility() {
           // Default: hide the CAMS button
           self.cams.isHidden = true
           
           // Only show CAMS button if isDerivative is "Y"
           guard self.isDerivative?.uppercased() == "Y" else {
               print("🔴 CAMS button hidden: isDerivative is not Y")
               return
           }
           
           // Check conditions for showing CAMS button
           if (self.isPennyDropSixth ?? "").isEmpty &&
               self.isDerivative == "Y" &&
               (self.camsClickCount ?? "").isEmpty &&
               self.consent == "N" {
               self.cams.isHidden = true
               print("🔴 Button hidden due to empty PennyDrop + Derivative Y + Consent N + CAMSClickCount empty")
               return
           }
           
           // 🟢 CASE 1: Derivative = Y, PennyDrop = Y
           if self.isDerivative == "Y" {
               if self.camsClickCount == "" {
                   if self.isGetDocumentsFromCAMS == "N", self.consent == "N" {
                       self.cams.isHidden = false  // ✅ Show button
                   }
               } else if self.camsClickCount == "1" {
                   if self.isGetDocumentsFromCAMS == "N", self.consent == "N" {
                       self.cams.isHidden = false
                   } else if self.isGetDocumentsFromCAMS == "Y", self.consent == "Y" {
                       self.cams.isHidden = true
                   }
               } else if let clickCount = self.camsClickCount,
                         let clickInt = Int(clickCount), clickInt < 2 {
                   self.cams.isHidden = true
               }
           }
           
           print("🟢 CAMS button visibility updated: isHidden = \(self.cams.isHidden)")
       }
    
    func redirectCams() {
            CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") {
                [self] tokenId in
                guard let tokenId = tokenId else {
                    // Handle the case where no tokens are available
                    CoreDataHelper.generateToken(
                        decodeByteArrayToString: self
                            .mobiledecodeArray ?? "",
                        USERID: self.fetchedUserId ?? "",
                        SessionId: self.fetchedSessionID ?? "",
                        entityName: "TokenMobile", deviceType: "W",
                        in: self.view
                    ) { success in
                        if success {
                            // Retry SIXTHAPI after token regeneration
                            self.redirectCams()
                        } else {
                            self.showBankTokenError(api: #function)
                        }
                    }
                    print("No tokens available. Please reload the tokens.")
                    return
                }
                let parameters: [String: Any?] = [
                    "UserId": fetchedUserId ?? "",
                    "PANNo": panNo ?? "",
                    "RegId": regId,
                    "SessionId": fetchedSessionID ?? "",
                    "Token": tokenId,
                    "CAMSfipid": CAMSfipid ?? "",
                    "Document": "INCOMEPROOF",
                    "subDocument": "Six Months Bank Statement"
                    
                ]
                if let jsonData = try? JSONSerialization.data(withJSONObject: parameters, options: .prettyPrinted),
                   let jsonString = String(data: jsonData, encoding: .utf8) {
                    print("RequestCAMS request:\n\(jsonString)")
                }
                print(parameters)
                let Url = "MultiPartImageUpload/RequestCAMS"
                
                apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
                    switch result {
                    case .success(let jsonResponse):
                        print("RequestCams Response: \(jsonResponse)")
                        if let errorCode = jsonResponse["ErrorCode"] as? String {
                            switch errorCode {
                            case "000000":
                                if let clientId = jsonResponse["clienttrnxid"] as? String,
                                   let redirectionUrl = jsonResponse["redirectionurl"] as? String {
                                    
                                    self.clienttrnxid = clientId
                                    print("Saved TxnId: \(clientId)")

                                    // consentHandle from RequestCAMS (empty if missing, so CAMS still opens)
                                    let consentHandle: String
                                    if let value = jsonResponse["consentHandle"] as? String {
                                        consentHandle = value
                                    } else if let value = jsonResponse["consentHandle"], !(value is NSNull) {
                                        consentHandle = "\(value)"
                                    } else {
                                        consentHandle = ""
                                    }
                                    print("Saved consentHandle: \(consentHandle.isEmpty ? "<empty>" : consentHandle)")
                                    
                                    DispatchQueue.main.async {
                                        if let vc = self.storyboard?.instantiateViewController(withIdentifier: "CamsVC") as? CamsVC {
                                            vc.fetchedUserId = self.fetchedUserId
                                            vc.fetchedSessionID = self.fetchedSessionID
                                            vc.panNo = self.panNo
                                            vc.regId = self.regId
                                            vc.clienttrnxid = clientId
                                            vc.consentHandle = consentHandle
                                            vc.mobiledecodeArray = self.mobiledecodeArray
                                            vc.redirectionUrl = redirectionUrl
                                            vc.PANName = self.PANName
                                            vc.EmailId = self.EmailId
                                            vc.CAMSfipid = self.CAMSfipid
                                            vc.comingFrom = .upiVC
                                            self.navigationController?.pushViewController(vc, animated: true)
                                        }
                                    }
                                } else {
                                    // Success code but clienttrnxid / redirectionurl missing
                                    self.showBankMissingData(jsonResponse, api: "RequestCAMS", field: "clienttrnxid/redirectionurl")
                                }
                            case "999992":
                                CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: self.fetchedUserId ?? "", SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "W",in: self.view) { success in
                                    if success {
                                        self.redirectCams()
                                        
                                    } else {
                                        DispatchQueue.main.async {
                                            self.showAlert(title: "Alert", message: "Token refresh failed. Please try again." + self.bankRef("RequestCAMS", "999992"))
                                        }
                                    }
                                }
                            default:
                                self.showBankApiError(jsonResponse, api: "RequestCAMS")
                            }
                        } else {
                            self.showBankMissingCode(jsonResponse, api: "RequestCAMS")
                        }
                    case .failure(let error):
                        self.showBankNetworkError(error, api: "RequestCAMS")
                    }
                }
            }
        }
    
    func showAlert(title: String, message: String) {
        showBankAlert(title: title, message: message)
    }
    
    /// Opens the chosen UPI app; shows an alert if iOS could not open it.
    private func openUPIApp(_ url: URL) {
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened, let self = self else { return }
            print("❌ Could not open UPI app: \(url.scheme ?? "")")
            self.upiLink = nil
            self.showBankAlert(message: "Unable to open the selected UPI app. Please try another UPI app or choose \"Add Bank Manually\"." + self.bankRef("UPI app", url.scheme ?? ""))
        }
    }
    
    /// Bank already added (manually) → only "Add Bank Manually" is shown as selected,
    /// "Verify with UPI" is un-selected (same as Android). Earlier both radios looked selected.
    private func showAddBankManuallySelected() {
        upiBtn.isSelected = false
        upiBtn.setImage(UIImage(systemName: "circle"), for: .normal)
        addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
        addBankBtn.layer.borderWidth = 1          // bordered box like Android
        addBankBtn.layer.borderColor = UIColor.appBorder.cgColor
        addBankBtn.layer.cornerRadius = 10
        // Inner space so the radio icon doesn't touch the border (button has no configuration,
        // so the legacy insets are used; iOS 15+ only marks this as deprecated)
        addBankBtn.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    }
    
    /// Lets the user retry UPI or choose "Add Bank Manually" again.
    private func enableBankOptions() {
        payButton.isEnabled = true
        addBankBtn.isEnabled = true
    }

    // MARK: - RPD not ready yet (ValidateIsReversePennyDropDone → 000001)

    /// Keeps the pending UPI link and checks again after 5 s (max 6 times ≈ 30 s).
    /// After that, asks the user: Check again / Cancel.
    private func handleRPDPending(_ jsonResponse: [String: Any]) {
        guard upiLink?.isEmpty == false else { return }   // payment flow was cancelled meanwhile
        if rpdPendingAttempts < rpdPendingMaxAttempts {
            rpdPendingAttempts += 1
            print("⏳ RPD not ready yet (000001) → re-check \(rpdPendingAttempts)/\(rpdPendingMaxAttempts) in \(Int(rpdPendingDelay)) s")
            isRPDRecheckScheduled = true
            LoaderView.shared.startLoader(in: view, withText: "Verifying your payment, please wait...")
            DispatchQueue.main.asyncAfter(deadline: .now() + rpdPendingDelay) { [weak self] in
                guard let self = self, self.isRPDRecheckScheduled else { return }
                self.isRPDRecheckScheduled = false
                LoaderView.shared.stopLoader()
                guard self.upiLink?.isEmpty == false, self.viewIfLoaded?.window != nil else {
                    print("⏹️ RPD re-check skipped (screen closed or payment cleared)")
                    return
                }
                self.startUpi()
            }
        } else {
            print("⌛ RPD still 000001 after \(rpdPendingMaxAttempts) re-checks → ask user")
            rpdPendingAttempts = 0
            let alert = UIAlertController(
                title: "Alert",
                message: "Payment verification is taking longer than usual. Please tap Check again in a moment.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: { _ in
                self.upiLink = nil
                self.enableBankOptions()
            }))
            alert.addAction(UIAlertAction(title: "Check again", style: .default, handler: { _ in
                self.startUpi()
            }))
            var presenter: UIViewController = self
            while let next = presenter.presentedViewController { presenter = next }
            presenter.present(alert, animated: true)
        }
    }

    // MARK: - RPD name mismatch (ValidateIsReversePennyDropDone → 000002)

    /// Text value from a response (String / number); empty when missing or null
    private func rpdValue(_ json: [String: Any], _ key: String) -> String {
        guard let value = json[key], !(value is NSNull) else { return "" }
        if let text = value as? String { return text.trimmingCharacters(in: .whitespaces) }
        return "\(value)"
    }

    /// Alert with Cancel / Proceed. Cancel → just close. Proceed → save bank details from the response.
    private func showRPDNameMismatchAlert(_ rpdResponse: [String: Any]) {
        let message = bankApiMessage(rpdResponse, fallback: "Penny drop failed due to name mismatch")
        // Read the bank values now (plain strings) – nil when account number / IFSC is missing
        let details = makeRPDBankDetails(rpdResponse)

        // TEMP DEBUG: what the RPD 000002 response contained
        rpdDebugLines = []
        rpdDebugAdd("RPD 000002 keys: \(rpdResponse.keys.sorted().joined(separator: ", "))")
        rpdDebugAdd("A/c: \(rpdDebugMask(rpdValue(rpdResponse, "BankAccountNumber"))), IFSC: \(rpdValue(rpdResponse, "IFSCCode").isEmpty ? "EMPTY" : rpdValue(rpdResponse, "IFSCCode"))")
        rpdDebugAdd("IsPennyDrop: \(rpdValue(rpdResponse, "IsPennyDrop").isEmpty ? "EMPTY" : rpdValue(rpdResponse, "IsPennyDrop"))")

        let alert = UIAlertController(title: "Alert", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "Proceed", style: .default, handler: { _ in
            // Block Pay / Add Bank Manually while saving (errors re-enable them)
            self.payButton.isEnabled = false
            self.addBankBtn.isEnabled = false
            // Wait until this alert has fully closed – otherwise the next alert can be silently dropped by iOS
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.proceedAfterRPDNameMismatch(details)
            }
        }))
        // If another alert is already on screen, show this one on top of it
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController { presenter = next }
        presenter.present(alert, animated: true)
    }

    /// Bank values from the RPD 000002 response (same key names as SaveTradingBankDPClientData).
    /// Returns nil when BankAccountNumber or IFSCCode is missing.
    private func makeRPDBankDetails(_ rpdResponse: [String: Any]) -> RPDBankDetails? {
        let accountNumber = rpdValue(rpdResponse, "BankAccountNumber")
        let ifsc = rpdValue(rpdResponse, "IFSCCode")
        guard !accountNumber.isEmpty, !ifsc.isEmpty else { return nil }

        let branchName = rpdValue(rpdResponse, "BranchName")
        var branchAddress = rpdValue(rpdResponse, "BankBranchAddress")
        if branchAddress.isEmpty { branchAddress = branchName }
        var isPennyDrop = rpdValue(rpdResponse, "IsPennyDrop")
        if isPennyDrop.isEmpty { isPennyDrop = "N" }

        return RPDBankDetails(
            bankName: rpdValue(rpdResponse, "BankName"),
            micrCode: rpdValue(rpdResponse, "MICRCode"),
            ifscCode: ifsc,
            branchName: branchName,
            bankBranchAddress: branchAddress,
            isPennyDrop: isPennyDrop,
            upiId: { let v = rpdValue(rpdResponse, "UPIID"); return v.isEmpty ? rpdValue(rpdResponse, "UPI_ID") : v }(),
            bankAccountNumber: accountNumber
        )
    }

    /// Safety check, then call SaveTradingBankDPClientData with the bank details from the RPD response
    private func proceedAfterRPDNameMismatch(_ details: RPDBankDetails?) {
        guard let details = details else {
            print("❌ RPD 000002 response has no BankAccountNumber / IFSCCode → not calling SaveTradingBankDPClientData")
            enableBankOptions()
            showBankAlert(message: "Bank details not received. Please add your bank details manually." + bankRef("ValidateIsReversePennyDropDone", "000002 bank details"))
            rpdDebugAdd("Path: DETAILS MISSING → save NOT called")
            rpdDebugShow()
            return
        }
        saveBankDetailsFromRPD(details)
    }

    /// Same API / keys as BankVC (Add Bank Manually), values taken from the RPD 000002 response
    private func saveBankDetailsFromRPD(_ details: RPDBankDetails) {
        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { tokenId in
            guard let tokenId = tokenId else {
                CoreDataHelper.generateToken(
                    decodeByteArrayToString: self.mobiledecodeArray ?? "",
                    USERID: self.fetchedUserId ?? "",
                    SessionId: self.fetchedSessionID ?? "",
                    entityName: "TokenMobile", deviceType: "W", in: self.view
                ) { success in
                    if success {
                        self.saveBankDetailsFromRPD(details)
                    } else {
                        self.enableBankOptions()
                        self.showBankTokenError(api: "SaveTradingBankDPClientData (RPD)")
                    }
                }
                return
            }

            let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
            let savedRegId = UserDefaults.standard.string(forKey: "RegId")
            let finalPAN: String = (self.panNo?.isEmpty == false ? self.panNo : savedPAN) ?? ""
            let finalRegId: String = (self.regId?.isEmpty == false ? self.regId : savedRegId) ?? ""

            let parameters: [String: Any] = [
                "BankName": details.bankName,
                "MICRCode": details.micrCode,
                "BrokeragePlanEquityName": "",
                "IFSCCode": details.ifscCode,
                "PanNo": finalPAN,
                "PinCode": "",
                "BankBranchAddress": details.bankBranchAddress,
                "IsPennyDrop": details.isPennyDrop,
                "UserId": self.fetchedUserId ?? "",
                "UPI_ID": details.upiId,
                "DPScheme": "",
                "BranchName": details.branchName,
                "TokenId": tokenId,
                "BrokeragePlanCommodityName": "",
                "RegId": finalRegId,
                "BankAccountNumber": details.bankAccountNumber,
                "IsReversePennyDrop": "Y"          // Y = saved from UPI (RPD name mismatch → Proceed)
            ]
            print("📤 SaveTradingBankDPClientData (after RPD 000002): \(parameters)")
            self.rpdDebugAdd("Path: SAVE called (IsPennyDrop \(details.isPennyDrop), UPI_ID \(details.upiId.isEmpty ? "empty" : details.upiId))")

            apiCall(url: "Client/SaveTradingBankDPClientData", method: "POST", parameters: parameters, view: self.view, loaderText: "We are saving your Bank Details, kindly wait...") { result in
                switch result {
                case .success(let jsonResponse):
                    print("SaveTradingBankDPClientData (RPD) Response: \(jsonResponse)")
                    self.rpdDebugAdd("Save response: \(jsonResponse["ErrorCode"] as? String ?? "NO CODE") – \(jsonResponse["ErrorMessage"] as? String ?? "nil")")
                    guard let errorCode = jsonResponse["ErrorCode"] as? String else {
                        self.enableBankOptions()
                        self.showBankMissingCode(jsonResponse, api: "SaveTradingBankDPClientData")
                        self.rpdDebugShow()
                        return
                    }
                    if errorCode != "000000" && errorCode != "999992" {
                        // shown after the normal error alert below
                        DispatchQueue.main.async { self.rpdDebugShow() }
                    }
                    switch errorCode {
                    case "000000":
                        DispatchQueue.main.async {
                            self.afterRPDBankSaved()
                        }
                    case "999992":
                        DispatchQueue.main.async {
                            CoreDataHelper.deleteAllTokens(entityName: "TokenMobile")
                            CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: self.fetchedUserId ?? "", SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "W", in: self.view) { success in
                                if success {
                                    self.saveBankDetailsFromRPD(details)
                                } else {
                                    self.enableBankOptions()
                        self.showBankTokenError(api: "SaveTradingBankDPClientData (RPD)")
                                }
                            }
                        }
                    case "531009":
                        // Same as Add Bank Manually: message, then back to Rejection if in that flow
                        self.enableBankOptions()
                        self.showBankAlert(title: "Message", message: self.bankApiMessage(jsonResponse) + self.bankRef("SaveTradingBankDPClientData", "531009")) {
                            if self.isRejectionFlow {
                                self.popToRejectionScreen()
                            }
                        }
                    default:
                        // 000002 / 904000 / others → show message, stay here with options enabled
                        self.enableBankOptions()
                        self.showBankApiError(jsonResponse, api: "SaveTradingBankDPClientData",
                                              fallback: "We could not save your bank details. Please try again.")
                    }
                case .failure(let error):
                    self.enableBankOptions()
                    self.showBankNetworkError(error, api: "SaveTradingBankDPClientData")
                    self.rpdDebugAdd("Save network error: \(error.localizedDescription)")
                    self.rpdDebugShow()
                }
            }
        }
    }

    /// Same rules as BankVC after SaveTradingBankDPClientData 000000
    private func afterRPDBankSaved() {
        print("✅ Bank saved after RPD name mismatch → ISCAMS: \(isCAMSFlag ?? "nil"), IsDerivative: \(isDerivative ?? "nil"), rejection: \(isRejectionFlow)")
        rpdDebugAdd("Before save → ISCAMS: \(isCAMSFlag ?? "nil"), IsDerivative: \(isDerivative ?? "nil"), Rejection: \(isRejectionFlow)")
        if isRejectionFlow {
            rpdDebugAdd("Decision: back to Rejection")
            rpdDebugShow {
                self.delegate?.reloadPageData()
                self.popToRejectionScreen()
            }
            return
        }
        if (isCAMSFlag ?? "").uppercased() == "N" || (isDerivative ?? "").uppercased() == "N" {
            rpdDebugAdd("Decision: Personal Info")
            rpdDebugShow {
                self.goToPersonalInfo()
            }
            return
        }
        // Derivative Y → refresh status (shows CAMS button / Continue as per existing rules)
        // Derivative Y → refresh status, then automatically open CAMS (if needed) or go to Personal Info
        rpdDebugAdd("Decision: refresh → auto CAMS / Personal Info (Derivative Y)")
        rpdDebugAwaitingRefresh = rpdDebugPopup
        autoContinueAfterMismatch = true
        SIXTHAPI(userID: fetchedUserId ?? "")
    }

    // MARK: - ⚠️ TEMP DEBUG helpers (remove with rpdDebugPopup)
    private func rpdDebugAdd(_ line: String) {
        print("🐞 [RPD DEBUG] \(line)")
        if rpdDebugPopup { rpdDebugLines.append(line) }
    }

    private func rpdDebugMask(_ text: String) -> String {
        if text.isEmpty { return "EMPTY" }
        return text.count > 4 ? "XXXX" + String(text.suffix(4)) : text
    }

    /// Shows the collected debug lines (if enabled), then runs `then` after OK
    private func rpdDebugShow(then: (@MainActor @Sendable () -> Void)? = nil) {
        guard rpdDebugPopup, !rpdDebugLines.isEmpty else { then?(); return }
        let text = rpdDebugLines.joined(separator: "\n")
        rpdDebugLines = []
        let alert = UIAlertController(title: "DEBUG (temporary)", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { _ in then?() }))
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController { presenter = next }
        presenter.present(alert, animated: true)
    }

    private func goToPersonalInfo() {
        let storyboard = UIStoryboard(name: "OtherDetails", bundle: Bundle.module)
        let vc = storyboard.instantiateViewController(identifier: "OtherDetailsVC") as! OtherDetailsVC
        let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
        let regIdSaved = UserDefaults.standard.string(forKey: "RegId")
        vc.panNo = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
        vc.regId = (regIdSaved?.isEmpty == false) ? regIdSaved : self.regId
        self.navigationController?.pushViewController(vc, animated: true)
    }
    
    //    func openUPIApps(upiLink: String) {
    //
    //        let alert = UIAlertController(
    //            title: "Choose Payment App",
    //            message: nil,
    //            preferredStyle: .actionSheet
    //        )
    //
    //        // Google Pay
    //        if let gpayURL = URL(
    //            string: upiLink.replacingOccurrences(
    //                of: "upi://",
    //                with: "tez://"
    //            )
    //        ),
    //           UIApplication.shared.canOpenURL(gpayURL) {
    //
    //            alert.addAction(
    //                UIAlertAction(title: "Google Pay", style: .default) { _ in
    //                    UIApplication.shared.open(gpayURL)
    //                }
    //            )
    //        }
    //
    //        // PhonePe
    //        if let phonepeURL = URL(
    //            string: upiLink.replacingOccurrences(
    //                of: "upi://",
    //                with: "phonepe://"
    //            )
    //        ),
    //           UIApplication.shared.canOpenURL(phonepeURL) {
    //
    //            alert.addAction(
    //                UIAlertAction(title: "PhonePe", style: .default) { _ in
    //                    UIApplication.shared.open(phonepeURL)
    //                }
    //            )
    //        }
    //
    //        // Paytm
    //        if let paytmURL = URL(
    //            string: upiLink.replacingOccurrences(
    //                of: "upi://",
    //                with: "paytmmp://"
    //            )
    //        ),
    //           UIApplication.shared.canOpenURL(paytmURL) {
    //
    //            alert.addAction(
    //                UIAlertAction(title: "Paytm", style: .default) { _ in
    //                    UIApplication.shared.open(paytmURL)
    //                }
    //            )
    //        }
    //
    //        alert.addAction(
    //            UIAlertAction(title: "Cancel", style: .cancel)
    //        )
    //
    //        // iPad Support
    //        if let popover = alert.popoverPresentationController {
    //            popover.sourceView = self.view
    //            popover.sourceRect = CGRect(
    //                x: self.view.bounds.midX,
    //                y: self.view.bounds.midY,
    //                width: 0,
    //                height: 0
    //            )
    //            popover.permittedArrowDirections = []
    //        }
    //
    //        self.present(alert, animated: true)
    //    }
    
    func openUPIApps(upiLink: String) {
        
        let alert = UIAlertController(
            title: "Choose Payment App",
            message: nil,
            preferredStyle: .actionSheet
        )
        
        // Google Pay

//        if let gpayURL = URL(
//                    string: upiLink.replacingOccurrences(
//                        of: "upi://",
//                        with: "upi://"
//                    )
//                ),
//                   UIApplication.shared.canOpenURL(gpayURL) {
//        
//                    alert.addAction(
//                        UIAlertAction(title: "Google Pay", style: .default) { _ in
//                            UIApplication.shared.open(gpayURL)
//                        }
//                    )
//                }
        
        let upiParams = upiLink
            .replacingOccurrences(of: "upi://pay?", with: "")
            .replacingOccurrences(of: "upi://", with: "")

        // Google Pay - Try multiple formats
        let gpayFormats = [
            "tez://upi/pay?\(upiParams)",
            "gpay://upi/pay?\(upiParams)",
            "tez://pay?\(upiParams)",
            "gpay://pay?\(upiParams)"
        ]

        for format in gpayFormats {
            if let gpayURL = URL(string: format),
               UIApplication.shared.canOpenURL(gpayURL) {
                print("✅ Working Google Pay URL:", gpayURL)
                alert.addAction(
                    UIAlertAction(title: "Google Pay", style: .default) { _ in
                        self.openUPIApp(gpayURL)
                    }
                )
                break
            }
        }

        
        // PhonePe
        if let phonepeURL = URL(
            string: upiLink.replacingOccurrences(
                of: "upi://",
                with: "phonepe://"
            )
        ),
           UIApplication.shared.canOpenURL(phonepeURL) {
            
            let phonepeAction = UIAlertAction(
                title: "PhonePe",
                style: .default
            ) { _ in
                self.openUPIApp(phonepeURL)
            }
            
            phonepeAction.setValue(
                UIImage(named: "phonepe")?.withRenderingMode(.alwaysOriginal),
                forKey: "image"
            )
            
            alert.addAction(phonepeAction)
        }
        
        // Paytm
        if let paytmURL = URL(
            string: upiLink.replacingOccurrences(
                of: "upi://",
                with: "paytmmp://"
            )
        ) {
//           UIApplication.shared.canOpenURL(paytmURL) {
//            
//            let paytmAction = UIAlertAction(
//                title: "Paytm",
//                style: .default
//            ) { _ in
//                UIApplication.shared.open(paytmURL)
//            }
//            
//            paytmAction.setValue(
//                UIImage(named: "paytm")?.withRenderingMode(.alwaysOriginal),
//                forKey: "image"
//            )
//            
//            alert.addAction(paytmAction)
//        }
//
            print("Paytm URL:", paytmURL)
            print("Can Open Paytm:", UIApplication.shared.canOpenURL(paytmURL))

            if UIApplication.shared.canOpenURL(paytmURL) {

                let paytmAction = UIAlertAction(
                    title: "Paytm",
                    style: .default
                ) { _ in
                    self.openUPIApp(paytmURL)
                }

                paytmAction.setValue(
                    UIImage(named: "paytm")?.withRenderingMode(.alwaysOriginal),
                    forKey: "image"
                )

                alert.addAction(paytmAction)
            }
            
            if let amazonURL = URL(
                string: upiLink.replacingOccurrences(
                    of: "upi://",
                    with: "amazonpay://"
                )
            ),
            UIApplication.shared.canOpenURL(amazonURL) {

                let amazonAction = UIAlertAction(
                    title: "Amazon Pay",
                    style: .default
                ) { _ in
                    self.openUPIApp(amazonURL)
                }

                alert.addAction(amazonAction)
            }
            
            if let bhimURL = URL(
                string: upiLink.replacingOccurrences(
                    of: "upi://",
                    with: "bhim://"
                )
            ),
            UIApplication.shared.canOpenURL(bhimURL) {

                let bhimAction = UIAlertAction(
                    title: "BHIM",
                    style: .default
                ) { _ in
                    self.openUPIApp(bhimURL)
                }

                alert.addAction(bhimAction)
            }
            
            if let credURL = URL(
                string: upiLink.replacingOccurrences(
                    of: "upi://",
                    with: "credpay://"
                )
            ),
            UIApplication.shared.canOpenURL(credURL) {

                let credAction = UIAlertAction(
                    title: "CRED",
                    style: .default
                ) { _ in
                    self.openUPIApp(credURL)
                }

                credAction.setValue(
                    UIImage(named: "cred")?.withRenderingMode(.alwaysOriginal),
                    forKey: "image"
                )

                alert.addAction(credAction)
            }
            
        }
        // No UPI app could be opened → earlier an empty sheet (only Cancel) was shown
        // and the pending link stayed set. Tell the user instead.
        if alert.actions.isEmpty {
            self.upiLink = nil
            showBankAlert(message: "No UPI app was found on this device. Please install a UPI app (Google Pay, PhonePe, Paytm, etc.) or choose \"Add Bank Manually\"." + bankRef("UPI apps", "None found"))
            return
        }
        
        alert.addAction(
            UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
                // User did not pay → don't validate when the app becomes active again
                self?.upiLink = nil
            }
        )
        
        // iPad support
        if let popover = alert.popoverPresentationController {
            popover.sourceView = self.view
            popover.sourceRect = CGRect(
                x: self.view.bounds.midX,
                y: self.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        
        self.present(alert, animated: true)
    }
}


//
//  UPIVC.swift
//  HemSdkQuickKyc
//
//  Created by Manas Datta on 14/05/26.
//f

//import UIKit
//

// MARK: - Rejection flow helper
extension UIViewController {
    /// Goes back to RejectionVC if it is in the navigation stack, otherwise one step back.
    func popToRejectionScreen(animated: Bool = true) {
        if let nav = navigationController,
           let rejectionVC = nav.viewControllers.last(where: { $0 is RejectionVC }) {
            nav.popToViewController(rejectionVC, animated: animated)
        } else {
            navigationController?.popViewController(animated: animated)
        }
    }
}


//class UPIVC: UIViewController {
//    
//    @IBOutlet weak var gpayView: UIView!
//    @IBOutlet weak var addBankBtn: UIButton!
//    @IBOutlet weak var upiBtn: UIButton!
//    @IBOutlet weak var payButton: UIButton!
//    @IBOutlet weak var upiLabel: UILabel!
//    @IBOutlet weak var fasterBtn: UIButton!
//    @IBOutlet weak var upiDetailsHeight: NSLayoutConstraint!
//    @IBOutlet weak var continueBtn: UIButton!
//    @IBOutlet weak var cams: UIButton!
//    
//    var fetchedUserId: String?
//    var fetchedSessionID: String?
//    var mobiledecodeArray: String?
//    var panNo: String?
//    var regId: String?
//    var upiLink: String?
//    var isUpiChecked = true
//    var reversePennyDropTxnId: String?
//    var reversePennyDropId: String?
//    var PanNo: String?
//    var RegId: String?
//    var decodeArray: String?
//    var CAMSfipid: String?
//    
//    var isDerivative: String?
//    var consent: String?
//    var camsClickCount: String?
//    var isGetDocumentsFromCAMS: String?
//    var isPennyDropSixth: String?
//    var PANName: String?
//    var EmailId: String?
//    var clienttrnxid: String?
//    
//    var isWaitingForUPIResult = false
//    
//    override func viewDidLoad() {
//        super.viewDidLoad()
//        
//        //        gpayView.layer.cornerRadius = 10
//        //        gpayView.layer.borderWidth = 1
//        //        gpayView.layer.borderColor = UIColor.appBorder.cgColor
//        
//        navigationItem.hidesBackButton = true
//        view.backgroundColor = .appBackground
//        addBankBtn.layer.cornerRadius = 10
//        addBankBtn.layer.borderWidth = 0.5
//        addBankBtn.layer.borderColor = UIColor.appBorder.cgColor
//        
//        upiBtn.isSelected = true
//        upiBtn.setImage(UIImage(systemName: "circle.inset.filled"), for: .normal)
//        //payButton.backgroundColor = .documentBackground
//        payButton.layer.cornerRadius = 10
//        //        payButton.isHidden = true
//        //        upiLabel.isHidden = true
//        
//        addBankBtn.layer.cornerRadius = 20
//        fasterBtn.layer.cornerRadius = 10
//        
//        cams.backgroundColor = .appPrimary
//        cams.layer.cornerRadius = 10
//        cams.isHidden = true // Initially hidden
//        
//        isUpiChecked = false
//        //gpayView.isHidden = true
//      //  upiDetailsHeight.constant = 0
//        continueBtn.isHidden = true
//        
//        CoreDataHelper.fetchUserId(entityName: "MobileUser") { [weak self] userId, sessionID , decodeByteArrayString in
//            guard let self = self else { return }
//            
//            if let userId = userId, let sessionID = sessionID {
//                self.fetchedUserId = userId
//                self.fetchedSessionID = sessionID
//                self.decodeArray = decodeByteArrayString
//                print("UserID: \(userId), SessionID: \(sessionID)")
//                SIXTHAPI(userID: fetchedUserId ?? "")
//            } else {
//                print("No UserID or SessionID found.")
//            }
//        }
//        continueBtn.layer.cornerRadius = 10
//        
//        NotificationCenter.default.addObserver(
//            self,
//            selector: #selector(appDidBecomeActive),
//            name: UIApplication.didBecomeActiveNotification,
//            object: nil
//        )
//        
//        let text = "We'll debit ₹ 1 from your account to verify the details. We'll refund this once the verification is complited. Please ensure you have UPI apps installed."
//
//        let attributedString = NSMutableAttributedString(
//            string: text,
//            attributes: [
//                .font: UIFont.systemFont(ofSize: 14)
//            ]
//        )
//
//        if let range = text.range(of: "Please ensure you have UPI apps installed.") {
//            let nsRange = NSRange(range, in: text)
//            attributedString.addAttribute(
//                .font,
//                value: UIFont.boldSystemFont(ofSize: 14),
//                range: nsRange
//            )
//        }
//
//        upiLabel.attributedText = attributedString
//    }
//    
//    @objc func appDidBecomeActive() {
//
//        print("🔥 App Became Active")
//
//        guard isWaitingForUPIResult else {
//            return
//        }
//
//        isWaitingForUPIResult = false
//
//        print("🔥 Checking Penny Drop Status")
//
//        print("TxnId =", reversePennyDropTxnId ?? "nil")
//        print("Id =", reversePennyDropId ?? "nil")
//
//        startUpi()
//    }
//    
//    @objc func handleUPICallback(_ notification: Notification) {
//
//        guard let url = notification.object as? URL else {
//            return
//        }
//
//        print("UPI Callback URL: \(url)")
//
//        let components = URLComponents(
//            url: url,
//            resolvingAgainstBaseURL: false
//        )
//
//        let status = components?.queryItems?
//            .first(where: { $0.name.lowercased() == "status" })?
//            .value
//
//        print("Status: \(status ?? "")")
//
//        if status?.uppercased() == "SUCCESS" {
//
//            startUpi()
//
//        } else {
//
//            print("Payment Failed")
//        }
//    }
//    
//    
//    @IBAction func camsBtn(_ sender: UIButton) {
//        redirectCams()
//    }
//    
//    @IBAction func addBankBtn(_ sender: UIButton) {
//        let storyboard = UIStoryboard(name: "Bank", bundle: Bundle.module)
//        let vc = storyboard.instantiateViewController(identifier: "BankVC") as! BankVC
//        let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
//        let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.PanNo
//        let regId = UserDefaults.standard.string(forKey: "RegId")
//        let regIdFinal = (regId?.isEmpty == false) ? regId : self.RegId
//        vc.panNo = finalPAN
//        vc.regId = regIdFinal
//        self.navigationController?.pushViewController(vc, animated: true)
//    }
//    
//    @IBAction func backBtn(_ sender: UIButton) {
//        let storyboard = UIStoryboard(name: "TradingandDemat", bundle: Bundle.module)
//        let vc = storyboard.instantiateViewController(identifier: "TradingandDematVC") as! TradingandDematVC
//        let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
//        let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
//        
//        let regId = UserDefaults.standard.string(forKey: "RegId")
//        let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
//        
//        vc.panNo = finalPAN
//        vc.regId = regIdFinal
//        self.navigationController?.pushViewController(vc, animated: true)
//    }
//    
//    
//    @IBAction func payButton(_ sender: UIButton) {
//        getUpiDetails()
//    }
//    
//    @IBAction func upiBtnTapped(_ sender: UIButton) {
////        isUpiChecked.toggle()
////
////        if isUpiChecked {
////            gpayView.isHidden = false
////            upiDetailsHeight.constant = 170
////        } else {
////            gpayView.isHidden = true
////            upiDetailsHeight.constant = 0
////        }
////
////        let imageName = isUpiChecked ? "circle.inset.filled" : "circle"
////        sender.setImage(UIImage(systemName: imageName), for: .normal)
////
////        UIView.animate(withDuration: 0.3) {
////            self.view.layoutIfNeeded()
////        }
//    }
//    
//    @IBAction func continueBtnTapped(_ sender: UIButton) {
//        switch sender.tag {
//            
//        case 1:
//            // Approved -> Other Page
//            
//                let storyboard = UIStoryboard(name: "OtherDetails", bundle: Bundle.module)
//                let vc = storyboard.instantiateViewController(identifier: "OtherDetailsVC") as! OtherDetailsVC
//                let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
//                let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
//                
//                let regId = UserDefaults.standard.string(forKey: "RegId")
//                let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
//                
//                vc.panNo = finalPAN
//                vc.regId = regIdFinal
//                self.navigationController?.pushViewController(vc, animated: true)
//            
//            
//        case 2:
//            // Rejected + ClickCount = 1 -> Bank Page
//            let storyboard = UIStoryboard(name: "Bank", bundle: Bundle.module)
//            let vc = storyboard.instantiateViewController(identifier: "BankVC") as! BankVC
//            self.navigationController?.pushViewController(vc, animated: true)
//            
//        case 3:
//            // Rejected + ClickCount = 2 -> Other Page
//            let storyboard = UIStoryboard(name: "OtherDetails", bundle: Bundle.module)
//                           let vc = storyboard.instantiateViewController(identifier: "OtherDetailsVC") as! OtherDetailsVC
//                           let savedPAN = UserDefaults.standard.string(forKey: "PanNo")
//                           let finalPAN = (savedPAN?.isEmpty == false) ? savedPAN : self.panNo
//                           
//                           let regId = UserDefaults.standard.string(forKey: "RegId")
//                           let regIdFinal = (regId?.isEmpty == false) ? regId : self.regId
//                           
//                           vc.panNo = finalPAN
//                           vc.regId = regIdFinal
//                           self.navigationController?.pushViewController(vc, animated: true)
//            
//        default:
//            break
//        }
//        
//    }
//    
//    private func fetchUserId() {
//        CoreDataHelper.fetchUserId(entityName: "MobileUser") { [weak self] userId, sessionID , decodeByteArrayString in
//            guard let self = self else { return }
//            
//            if let userId = userId, let sessionID = sessionID {
//                self.fetchedUserId = userId
//                self.fetchedSessionID = sessionID
//                self.mobiledecodeArray = decodeByteArrayString
//                print("UserID: \(userId), SessionID: \(sessionID)")
//                self.getUpiDetails()
//            } else {
//                print("No UserID or SessionID found.")
//            }
//        }
//    }
//    
//    func getUpiDetails(){
//        
//        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { [self] tokenId in
//            guard let tokenId = tokenId else {
//                // Handle the case where no tokens are available
//                CoreDataHelper.generateToken(
//                    decodeByteArrayToString: self
//                        .mobiledecodeArray ?? "",
//                    USERID: self.fetchedUserId ?? "",
//                    SessionId: self.fetchedSessionID ?? "",
//                    entityName: "TokenMobile", deviceType: "W",
//                    in: self.view
//                ) { success in
//                    if success {
//                        // Retry SIXTHAPI after token regeneration
//                        self.getUpiDetails()
//                    } else {
//                        self.showBankTokenError(api: #function)
//                    }
//                }
//                print("No tokens available. Please reload the tokens.")
//                return
//            }
//            let parameters: [String: Any?] = [
//                "PANNo": panNo,
//                "RegId": regId,
//                "UserId": fetchedUserId,
//                "SessionId": fetchedSessionID,
//                "Token": tokenId
//            ]
//            print(parameters)
//            let Url = "PennyDrop/RequestToReversePennyDrop"
//            
//            apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
//                switch result {
//                case .success(let jsonResponse):
//                    print("RequestToReversePennyDrop Response: \(jsonResponse)")
//                    if let errorCode = jsonResponse["ErrorCode"] as? String {
//                        switch errorCode {
//                        case "000000":
//                            
//                            self.reversePennyDropTxnId =
//                            jsonResponse["transactionid"] as? String
//                            self.reversePennyDropId =
//                            jsonResponse["Id"] as? String
//                            
//                            DispatchQueue.main.async {
//                                if let upiLink = jsonResponse["UpiLink"] as? String {
//                                    
//                                    print("UPI LINK = \(upiLink)")
//                                    
//                                    if upiLink.lowercased().hasPrefix("upi://") {
//                                        
//                                        self.openUPIApps(upiLink: upiLink)
//                                        
//                                    } else {
//                                        
//                                        self.showAlert(
//                                            title: "Invalid UPI Link",
//                                            message: "Received invalid UPI URL from server."
//                                        )
//                                    }
//                                }
//                                
//                                //                                if let upiLink = jsonResponse["UpiLink"] as? String,
//                                //                                   let url = URL(string: upiLink) {
//                                //
//                                //                                    // Check if device can open UPI app
//                                //                                    if UIApplication.shared.canOpenURL(url) {
//                                //
//                                //                                        UIApplication.shared.open(url, options: [:]) { success in
//                                //                                            print("UPI App Opened: \(success)")
//                                //                                        }
//                                //
//                                //                                    } else {
//                                //
//                                //                                        self.showAlert(
//                                //                                            title: "UPI App Not Found",
//                                //                                            message: "Please install any UPI app like Google Pay, PhonePe or Paytm."
//                                //                                        )
//                                //                                    }
//                                //
//                                //                                } else {
//                                //                                    print("Invalid UPI Link")
//                                //                                }
//                            }
//                        default:
//                            print("Unhandled error code: \(errorCode)")
//                        }
//                    }
//                case .failure(let error):
//                    print("Login API call failed: \(error.localizedDescription)")
//                }
//            }
//        }
//    }
//    
//    func startUpi(){
//        
//        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { [self] tokenId in
//            guard let tokenId = tokenId else {
//                // Handle the case where no tokens are available
//                CoreDataHelper.generateToken(
//                    decodeByteArrayToString: self
//                        .mobiledecodeArray ?? "",
//                    USERID: self.fetchedUserId ?? "",
//                    SessionId: self.fetchedSessionID ?? "",
//                    entityName: "TokenMobile", deviceType: "W",
//                    in: self.view
//                ) { success in
//                    if success {
//                        // Retry SIXTHAPI after token regeneration
//                        self.startUpi()
//                    } else {
//                        self.showBankTokenError(api: #function)
//                    }
//                }
//                print("No tokens available. Please reload the tokens.")
//                return
//            }
//            let parameters: [String: Any?] = [
//                "PANNo": panNo,
//                "RegId": regId,
//                "UserId": fetchedUserId,
//                "SessionId": fetchedSessionID,
//                "Token": tokenId,
//                "TxnId": reversePennyDropTxnId ?? "",
//                "Id": reversePennyDropId ?? "",
//                "Status": nil,
//                "IsPennyDrop": nil,
//                "Remark": nil
//            ]
//            print(parameters)
//            let Url = "PennyDrop/ValidateIsReversePennyDropDone"
//            
//            apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
//                switch result {
//                case .success(let jsonResponse):
//                    print("ValidateIsReversePennyDropDone Response: \(jsonResponse)")
//                    if let errorCode = jsonResponse["ErrorCode"] as? String {
//                        switch errorCode {
//                        case "000000":
//                            print("Unhandled error code: \(errorCode)")
//                        default:
//                            print("Unhandled error code: \(errorCode)")
//                        }
//                    }
//                case .failure(let error):
//                    print("Login API call failed: \(error.localizedDescription)")
//                }
//            }
//        }
//    }
//    
////    func SIXTHAPI(userID:String){
////        CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { tokenId in
////            guard let tokenId = tokenId else {
////                // Handle the case where no tokens are available
////                CoreDataHelper.generateToken(
////                    decodeByteArrayToString: self.mobiledecodeArray ?? "",
////                    USERID: self.fetchedUserId ?? "",
////                    SessionId: self.fetchedSessionID ?? "",
////                    entityName: "TokenMobile", deviceType: "M", in: self.view
////                ) { success in
////                    if success {
////                        // Retry SIXTHAPI after token regeneration
////                        self.SIXTHAPI(userID: userID)
////                    } else {
////                        self.showBankTokenError(api: #function)
////                    }
////                }
////                print("No tokens available. Please reload the tokens.")
////                return
////            }
////            let parameters: [String: Any] = [
////                "UserId": self.fetchedUserId ?? "",
////                "TokenId": tokenId
////            ]
////            print("GetActiveApplicationCL\(parameters)")
////            let sixthUrl = "ActiveApplication/GetActiveApplicationCL"
////            // API call
////            apiCall(url: sixthUrl, method: "POST", parameters: parameters, view: self.view,loaderText: "Kindly wait we are fetching your details...") { result in
////                switch result {
////                case .success(let jsonResponse):
////
////                    print("GetActiveApplicationCL: \(jsonResponse)")
////                    let bankDpTradStatus = jsonResponse["BankDpTradStatus"] as? String ?? ""
////                    let isDerivative = jsonResponse["IsDerivative"] as? String ?? ""
////                    let camsClickCount = jsonResponse["CAMSClickCount"] as? String ?? ""
////                    let isCAMS = jsonResponse["ISCAMS"] as? String ?? ""
////
////                    if let errorCode = jsonResponse["ErrorCode"] as? String {
////                        switch errorCode {
////                        case "999992":
////                            DispatchQueue.main.async {
////                                CoreDataHelper.deleteAllTokens(entityName: "TokenMobile")
////                                print("All TokenMobile entries deleted due to error code 999992")
////
////                                // Regenerate tokens
////                                CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: userID, SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "M",in: self.view) { success in
////                                    if success {
////                                        // Retry SIXTHAPI after token regeneration
////                                        self.SIXTHAPI(userID: userID)
////                                    } else {
////                                        self.showBankTokenError(api: #function)
////                                    }
////                                }
////                            }
////
////                        case "000000":
////                            DispatchQueue.main.async {
////
////                                self.continueBtn.isHidden = true
////
////                                // Case 1: PAGE PENDING
////                                if bankDpTradStatus.uppercased() == "PAGE PENDING" {
////
////                                    self.continueBtn.isHidden = true
////
////                                }
////                                // Case 2: APPROVED
////                                else if bankDpTradStatus.uppercased() == "APPROVED" {
////                                    self.addBankBtn.isEnabled = false
////                                    self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
////                                    self.continueBtn.isHidden = false
////                                    self.continueBtn.tag = 1
////
////                                }
////                                // Case 3: REJECTED + Derivative Y + CAMS Y + ClickCount 1
////                                else if bankDpTradStatus.uppercased() == "REJECTED",
////                                        isDerivative.uppercased() == "Y",
////                                        isCAMS.uppercased() == "Y",
////                                        camsClickCount == "1" {
////
////                                    self.addBankBtn.isEnabled = false
////                                    self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
////                                    self.continueBtn.isHidden = false
////                                    self.continueBtn.tag = 2
////
////                                }
////                                // Case 4: REJECTED + Derivative Y + CAMS Y + ClickCount 2
////                                else if bankDpTradStatus.uppercased() == "REJECTED",
////                                        isDerivative.uppercased() == "Y",
////                                        isCAMS.uppercased() == "Y",
////                                        camsClickCount == "2" {
////
////                                    self.addBankBtn.isEnabled = false
////                                    self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
////                                    self.continueBtn.isHidden = false
////                                    self.continueBtn.tag = 3
////                                }
////                            }
////
////                        default:
////                            print("Unhandled error code: \(errorCode)")
////                        }
////                    }
////                case .failure(let error):
////                    print("SIXTHAPI API call failed: \(error.localizedDescription)")
////                }
////            }
////        }
////    }
//    
//    func SIXTHAPI(userID:String){
//            CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") { tokenId in
//                guard let tokenId = tokenId else {
//                    CoreDataHelper.generateToken(
//                        decodeByteArrayToString: self.mobiledecodeArray ?? "",
//                        USERID: self.fetchedUserId ?? "",
//                        SessionId: self.fetchedSessionID ?? "",
//                        entityName: "TokenMobile", deviceType: "M", in: self.view
//                    ) { success in
//                        if success {
//                            self.SIXTHAPI(userID: userID)
//                        } else {
//                            self.showBankTokenError(api: #function)
//                        }
//                    }
//                    return
//                }
//                
//                let parameters: [String: Any] = [
//                    "UserId": self.fetchedUserId ?? "",
//                    "TokenId": tokenId
//                ]
//                print("GetActiveApplicationCL\(parameters)")
//                let sixthUrl = "ActiveApplication/GetActiveApplicationCL"
//                
//                apiCall(url: sixthUrl, method: "POST", parameters: parameters, view: self.view, loaderText: "Kindly wait we are fetching your details...") { result in
//                    switch result {
//                    case .success(let jsonResponse):
//                        print("GetActiveApplicationCL: \(jsonResponse)")
//                        
//                        let bankDpTradStatus = jsonResponse["BankDpTradStatus"] as? String ?? ""
//                        self.isDerivative = jsonResponse["IsDerivative"] as? String ?? ""
//                        self.camsClickCount = jsonResponse["CAMSClickCount"] as? String ?? ""
//                        let isCAMS = jsonResponse["ISCAMS"] as? String ?? ""
//                        self.consent = jsonResponse["IsConsentSubmitted"] as? String
//                        self.isGetDocumentsFromCAMS = jsonResponse["IsGetDocumentsFromCAMS"] as? String
//                        self.isPennyDropSixth = jsonResponse["IsPennyDrop"] as? String ?? ""
//                        self.CAMSfipid = jsonResponse["CAMSBankNameForfipid"] as? String
//                        self.PANName = jsonResponse["PANName"] as? String
//                        self.EmailId = jsonResponse["EmailId"] as? String
//                        
//                        if let errorCode = jsonResponse["ErrorCode"] as? String {
//                            switch errorCode {
//                            case "999992":
//                                DispatchQueue.main.async {
//                                    CoreDataHelper.deleteAllTokens(entityName: "TokenMobile")
//                                    print("All TokenMobile entries deleted due to error code 999992")
//                                    CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: userID, SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "M",in: self.view) { success in
//                                        if success {
//                                            self.SIXTHAPI(userID: userID)
//                                        } else {
//                                            self.showBankTokenError(api: #function)
//                                        }
//                                    }
//                                }
//                                
//                            case "000000":
//                                DispatchQueue.main.async {
//                                    // Update CAMS button visibility based on isDerivative
//                                    self.updateCAMSButtonVisibility()
//                                    
//                                    self.continueBtn.isHidden = true
//                                    
//                                    // Case 1: PAGE PENDING
//                                    if bankDpTradStatus.uppercased() == "PAGE PENDING" {
//                                        self.continueBtn.isHidden = true
//                                    }
//                                    // Case 2: APPROVED
//                                    else if bankDpTradStatus.uppercased() == "APPROVED" {
//                                        self.addBankBtn.isEnabled = false
//                                        self.payButton.isEnabled = false
//                                        self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
//                                        self.continueBtn.isHidden = false
//                                        self.continueBtn.tag = 1
//                                    }
//                                    // Case 3: REJECTED + Derivative Y + CAMS Y + ClickCount 1
//                                    else if bankDpTradStatus.uppercased() == "REJECTED",
//                                            self.isDerivative?.uppercased() == "Y",
//                                            isCAMS.uppercased() == "Y",
//                                            self.camsClickCount == "1" {
//                                        self.addBankBtn.isEnabled = false
//                                        self.payButton.isEnabled = false
//                                        self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
//                                        self.continueBtn.isHidden = false
//                                        self.continueBtn.tag = 2
//                                    }
//                                    // Case 4: REJECTED + Derivative Y + CAMS Y + ClickCount 2
//                                    else if bankDpTradStatus.uppercased() == "REJECTED",
//                                            self.isDerivative?.uppercased() == "Y",
//                                            isCAMS.uppercased() == "Y",
//                                            self.camsClickCount == "2" {
//                                        self.addBankBtn.isEnabled = false
//                                        self.payButton.isEnabled = false
//                                        self.addBankBtn.setImage(UIImage(systemName: "circle.circle.fill"), for: .normal)
//                                        self.continueBtn.isHidden = false
//                                        self.continueBtn.tag = 3
//                                    }
//                                }
//                                
//                            default:
//                                print("Unhandled error code: \(errorCode)")
//                            }
//                        }
//                    case .failure(let error):
//                        print("SIXTHAPI API call failed: \(error.localizedDescription)")
//                    }
//                }
//            }
//        }
//    
//    func updateCAMSButtonVisibility() {
//           // Default: hide the CAMS button
//           self.cams.isHidden = true
//           
//           // Only show CAMS button if isDerivative is "Y"
//           guard self.isDerivative?.uppercased() == "Y" else {
//               print("🔴 CAMS button hidden: isDerivative is not Y")
//               return
//           }
//           
//           // Check conditions for showing CAMS button
//           if (self.isPennyDropSixth ?? "").isEmpty &&
//               self.isDerivative == "Y" &&
//               (self.camsClickCount ?? "").isEmpty &&
//               self.consent == "N" {
//               self.cams.isHidden = true
//               print("🔴 Button hidden due to empty PennyDrop + Derivative Y + Consent N + CAMSClickCount empty")
//               return
//           }
//           
//           // 🟢 CASE 1: Derivative = Y, PennyDrop = Y
//           if self.isDerivative == "Y" {
//               if self.camsClickCount == "" {
//                   if self.isGetDocumentsFromCAMS == "N", self.consent == "N" {
//                       self.cams.isHidden = false  // ✅ Show button
//                   }
//               } else if self.camsClickCount == "1" {
//                   if self.isGetDocumentsFromCAMS == "N", self.consent == "N" {
//                       self.cams.isHidden = false
//                   } else if self.isGetDocumentsFromCAMS == "Y", self.consent == "Y" {
//                       self.cams.isHidden = true
//                   }
//               } else if let clickCount = self.camsClickCount,
//                         let clickInt = Int(clickCount), clickInt < 2 {
//                   self.cams.isHidden = true
//               }
//           }
//           
//           print("🟢 CAMS button visibility updated: isHidden = \(self.cams.isHidden)")
//       }
//    
//    func redirectCams() {
//            CoreDataHelper.fetchAndRemoveFirstToken(entityName: "TokenMobile") {
//                [self] tokenId in
//                guard let tokenId = tokenId else {
//                    // Handle the case where no tokens are available
//                    CoreDataHelper.generateToken(
//                        decodeByteArrayToString: self
//                            .mobiledecodeArray ?? "",
//                        USERID: self.fetchedUserId ?? "",
//                        SessionId: self.fetchedSessionID ?? "",
//                        entityName: "TokenMobile", deviceType: "M",
//                        in: self.view
//                    ) { success in
//                        if success {
//                            // Retry SIXTHAPI after token regeneration
//                            self.redirectCams()
//                        } else {
//                            self.showBankTokenError(api: #function)
//                        }
//                    }
//                    print("No tokens available. Please reload the tokens.")
//                    return
//                }
//                let parameters: [String: Any?] = [
//                    "UserId": fetchedUserId ?? "",
//                    "PANNo": panNo ?? "",
//                    "RegId": regId,
//                    "SessionId": fetchedSessionID ?? "",
//                    "Token": tokenId,
//                    "CAMSfipid": CAMSfipid ?? "",
//                    "Document": "INCOMEPROOF",
//                    "subDocument": "Six Months Bank Statement"
//                    
//                ]
//                if let jsonData = try? JSONSerialization.data(withJSONObject: parameters, options: .prettyPrinted),
//                   let jsonString = String(data: jsonData, encoding: .utf8) {
//                    print("RequestCAMS request:\n\(jsonString)")
//                }
//                print(parameters)
//                let Url = "MultiPartImageUpload/RequestCAMS"
//                
//                apiCall(url: Url, method: "POST", parameters: parameters as [String : Any], view: self.view) { result in
//                    switch result {
//                    case .success(let jsonResponse):
//                        print("RequestCams Response: \(jsonResponse)")
//                        if let errorCode = jsonResponse["ErrorCode"] as? String {
//                            switch errorCode {
//                            case "000000":
//                                if let clientId = jsonResponse["clienttrnxid"] as? String,
//                                   let redirectionUrl = jsonResponse["redirectionurl"] as? String {
//                                    
//                                    self.clienttrnxid = clientId
//                                    print("Saved TxnId: \(clientId)")
//                                    
//                                    DispatchQueue.main.async {
//                                        if let vc = self.storyboard?.instantiateViewController(withIdentifier: "CamsVC") as? CamsVC {
//                                            vc.fetchedUserId = self.fetchedUserId
//                                            vc.fetchedSessionID = self.fetchedSessionID
//                                            vc.panNo = self.panNo
//                                            vc.regId = self.regId
//                                            vc.clienttrnxid = clientId
//                                            vc.mobiledecodeArray = self.mobiledecodeArray
//                                            vc.redirectionUrl = redirectionUrl
//                                            vc.PANName = self.PANName
//                                            vc.EmailId = self.EmailId
//                                            vc.CAMSfipid = self.CAMSfipid
//                                            vc.comingFrom = .upiVC
//                                            self.navigationController?.pushViewController(vc, animated: true)
//                                        }
//                                    }
//                                }
//                            case "999992":
//                                CoreDataHelper.generateToken(decodeByteArrayToString: self.mobiledecodeArray ?? "", USERID: self.fetchedUserId ?? "", SessionId: self.fetchedSessionID ?? "", entityName: "TokenMobile", deviceType: "M",in: self.view) { success in
//                                    if success {
//                                        self.redirectCams()
//                                        
//                                    } else {
//                                        DispatchQueue.main.async {
//                                            self.showAlert(title: "Alert", message: "Token refresh failed. Please try again.")
//                                        }
//                                    }
//                                }
//                            default:
//                                print("Unhandled error code: \(errorCode)")
//                            }
//                        }
//                    case .failure(let error):
//                        print("Login API call failed: \(error.localizedDescription)")
//                    }
//                }
//            }
//        }
//    
//    func showAlert(title: String, message: String) {
//        let alert = UIAlertController(
//            title: title,
//            message: message,
//            preferredStyle: .alert
//        )
//        
//        alert.addAction(UIAlertAction(title: "OK", style: .default))
//        present(alert, animated: true)
//    }
//    
//    //    func openUPIApps(upiLink: String) {
//    //
//    //        let alert = UIAlertController(
//    //            title: "Choose Payment App",
//    //            message: nil,
//    //            preferredStyle: .actionSheet
//    //        )
//    //
//    //        // Google Pay
//    //        if let gpayURL = URL(
//    //            string: upiLink.replacingOccurrences(
//    //                of: "upi://",
//    //                with: "tez://"
//    //            )
//    //        ),
//    //           UIApplication.shared.canOpenURL(gpayURL) {
//    //
//    //            alert.addAction(
//    //                UIAlertAction(title: "Google Pay", style: .default) { _ in
//    //                    UIApplication.shared.open(gpayURL)
//    //                }
//    //            )
//    //        }
//    //
//    //        // PhonePe
//    //        if let phonepeURL = URL(
//    //            string: upiLink.replacingOccurrences(
//    //                of: "upi://",
//    //                with: "phonepe://"
//    //            )
//    //        ),
//    //           UIApplication.shared.canOpenURL(phonepeURL) {
//    //
//    //            alert.addAction(
//    //                UIAlertAction(title: "PhonePe", style: .default) { _ in
//    //                    UIApplication.shared.open(phonepeURL)
//    //                }
//    //            )
//    //        }
//    //
//    //        // Paytm
//    //        if let paytmURL = URL(
//    //            string: upiLink.replacingOccurrences(
//    //                of: "upi://",
//    //                with: "paytmmp://"
//    //            )
//    //        ),
//    //           UIApplication.shared.canOpenURL(paytmURL) {
//    //
//    //            alert.addAction(
//    //                UIAlertAction(title: "Paytm", style: .default) { _ in
//    //                    UIApplication.shared.open(paytmURL)
//    //                }
//    //            )
//    //        }
//    //
//    //        alert.addAction(
//    //            UIAlertAction(title: "Cancel", style: .cancel)
//    //        )
//    //
//    //        // iPad Support
//    //        if let popover = alert.popoverPresentationController {
//    //            popover.sourceView = self.view
//    //            popover.sourceRect = CGRect(
//    //                x: self.view.bounds.midX,
//    //                y: self.view.bounds.midY,
//    //                width: 0,
//    //                height: 0
//    //            )
//    //            popover.permittedArrowDirections = []
//    //        }
//    //
//    //        self.present(alert, animated: true)
//    //    }
//    
//    func openUPIApps(upiLink: String) {
//        
//        let alert = UIAlertController(
//            title: "Choose Payment App",
//            message: nil,
//            preferredStyle: .actionSheet
//        )
//        
//        // Google Pay
//        if let gpayURL = URL(
//            string: upiLink.replacingOccurrences(
//                of: "upi://",
//                with: "tez://"
//            )
//        ),
//           UIApplication.shared.canOpenURL(gpayURL) {
//            
//            let gpayAction = UIAlertAction(
//                title: "Google Pay",
//                style: .default
//            ) { _ in
//                self.isWaitingForUPIResult = true
//                UIApplication.shared.open(gpayURL)
//            }
//            
//            gpayAction.setValue(
//                UIImage(named: "gpay")?.withRenderingMode(.alwaysOriginal),
//                forKey: "image"
//            )
//            
//            alert.addAction(gpayAction)
//        }
//        
//        // PhonePe
//        if let phonepeURL = URL(
//            string: upiLink.replacingOccurrences(
//                of: "upi://",
//                with: "phonepe://"
//            )
//        ),
//           UIApplication.shared.canOpenURL(phonepeURL) {
//            
//            let phonepeAction = UIAlertAction(
//                title: "PhonePe",
//                style: .default
//            ) { _ in
//                self.isWaitingForUPIResult = true
//                UIApplication.shared.open(phonepeURL)
//            }
//            
//            phonepeAction.setValue(
//                UIImage(named: "phonepe")?.withRenderingMode(.alwaysOriginal),
//                forKey: "image"
//            )
//            
//            alert.addAction(phonepeAction)
//        }
//        
//        // Paytm
//        if let paytmURL = URL(
//            string: upiLink.replacingOccurrences(
//                of: "upi://",
//                with: "paytmmp://"
//            )
//        ) {
////           UIApplication.shared.canOpenURL(paytmURL) {
////
////            let paytmAction = UIAlertAction(
////                title: "Paytm",
////                style: .default
////            ) { _ in
////                UIApplication.shared.open(paytmURL)
////            }
////
////            paytmAction.setValue(
////                UIImage(named: "paytm")?.withRenderingMode(.alwaysOriginal),
////                forKey: "image"
////            )
////
////            alert.addAction(paytmAction)
////        }
////
//            print("Paytm URL:", paytmURL)
//            print("Can Open Paytm:", UIApplication.shared.canOpenURL(paytmURL))
//
//            if UIApplication.shared.canOpenURL(paytmURL) {
//
//                let paytmAction = UIAlertAction(
//                    title: "Paytm",
//                    style: .default
//                ) { _ in
//                    self.isWaitingForUPIResult = true
//                    UIApplication.shared.open(paytmURL)
//                }
//
//                paytmAction.setValue(
//                    UIImage(named: "paytm")?.withRenderingMode(.alwaysOriginal),
//                    forKey: "image"
//                )
//
//                alert.addAction(paytmAction)
//            }
//            
//            if let amazonURL = URL(
//                string: upiLink.replacingOccurrences(
//                    of: "upi://",
//                    with: "amazonpay://"
//                )
//            ),
//            UIApplication.shared.canOpenURL(amazonURL) {
//
//                let amazonAction = UIAlertAction(
//                    title: "Amazon Pay",
//                    style: .default
//                ) { _ in
//                    self.isWaitingForUPIResult = true
//                    UIApplication.shared.open(amazonURL)
//                }
//
//                alert.addAction(amazonAction)
//            }
//            
//            if let bhimURL = URL(
//                string: upiLink.replacingOccurrences(
//                    of: "upi://",
//                    with: "bhim://"
//                )
//            ),
//            UIApplication.shared.canOpenURL(bhimURL) {
//
//                let bhimAction = UIAlertAction(
//                    title: "BHIM",
//                    style: .default
//                ) { _ in
//                    self.isWaitingForUPIResult = true
//                    UIApplication.shared.open(bhimURL)
//                }
//
//                alert.addAction(bhimAction)
//            }
//            
//            if let credURL = URL(
//                string: upiLink.replacingOccurrences(
//                    of: "upi://",
//                    with: "credpay://"
//                )
//            ),
//            UIApplication.shared.canOpenURL(credURL) {
//
//                let credAction = UIAlertAction(
//                    title: "CRED",
//                    style: .default
//                ) { _ in
//                    self.isWaitingForUPIResult = true
//                    UIApplication.shared.open(credURL)
//                }
//
//                credAction.setValue(
//                    UIImage(named: "cred")?.withRenderingMode(.alwaysOriginal),
//                    forKey: "image"
//                )
//
//                alert.addAction(credAction)
//            }
//            
//        }
//        alert.addAction(
//            UIAlertAction(title: "Cancel", style: .cancel)
//        )
//        
//        // iPad support
//        if let popover = alert.popoverPresentationController {
//            popover.sourceView = self.view
//            popover.sourceRect = CGRect(
//                x: self.view.bounds.midX,
//                y: self.view.bounds.midY,
//                width: 0,
//                height: 0
//            )
//            popover.permittedArrowDirections = []
//        }
//        
//        self.present(alert, animated: true)
//    }
//}
