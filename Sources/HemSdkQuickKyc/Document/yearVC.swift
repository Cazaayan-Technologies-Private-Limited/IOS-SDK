//
//  yearVC.swift
//  t5
//
//  Created by manas dutta on 22/12/25.
//

import UIKit

class yearVC: UIViewController {

    @IBOutlet weak var holderView: UIView!
    @IBOutlet weak var secondYear: UIButton!
    @IBOutlet weak var firstYear: UIButton!
    
    var identifier: String = ""
    weak var delegate : didselectdocumentType?
    
    /// Financial years shown in the popup, based on today's date (Indian FY: April – March).
    /// e.g. in Dec 2026 → ["2025-26", "2026-27"] (previous FY, current FY)
    nonisolated static func financialYearOptions(for date: Date = Date()) -> [String] {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        let currentStart = month >= 4 ? year : year - 1
        func label(_ start: Int) -> String {
            let end = (start + 1) % 100
            return "\(start)-\(String(format: "%02d", end))"
        }
        return [label(currentStart - 1), label(currentStart)]
    }

    private let years = yearVC.financialYearOptions()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        holderView.layer.cornerRadius = 10
        firstYear.setTitle(years[0], for: .normal)
        secondYear.setTitle(years[1], for: .normal)
    }
    
    @IBAction func cancelBtn(_ sender: UIButton) {
        dismiss(animated: true)
    }

    @IBAction func firstYearBtn(_ sender: UIButton) {
        delegate?.didselectdocument(documenttype: years[0], identifier: identifier)
        dismiss(animated: true)
    }
    
    @IBAction func secondYearBtn(_ sender: UIButton) {
        delegate?.didselectdocument(documenttype: years[1], identifier: identifier)
        dismiss(animated: true)
    }
}
