import AppKit

@MainActor
final class SpeechBubbleView: NSView {
    private let contentContainer = NSView()
    private let legacyBackgroundView = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")
    private let inputRow = NSStackView()
    private let imageView = NSImageView()
    private let imageTitleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let stepper = NSStepper()
    private let minuteLabel = NSTextField(labelWithString: "分钟")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private var primaryTopToLabel: NSLayoutConstraint!
    private var primaryTopToInput: NSLayoutConstraint!
    private var primaryTopToImage: NSLayoutConstraint!
    private var primaryTopToImageTitle: NSLayoutConstraint!
    private var secondaryTopToLabel: NSLayoutConstraint!
    private var secondaryTopToInput: NSLayoutConstraint!
    private var secondaryTopToImage: NSLayoutConstraint!
    private var secondaryTopToImageTitle: NSLayoutConstraint!
    private var primaryToSecondary: NSLayoutConstraint!
    private var primaryTrailingSingle: NSLayoutConstraint!
    private var equalButtonWidths: NSLayoutConstraint!

    var inputValue: String {
        valueLabel.stringValue
    }

    var onPrimary: ((String?) -> Void)?
    var onSecondary: (() -> Void)?

    override var isHidden: Bool {
        didSet {
            if #unavailable(macOS 26.0) {
                legacyBackgroundView.state = isHidden ? .inactive : .followsWindowActiveState
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let cornerRadius: CGFloat = 20
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.14
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        if #available(macOS 26.0, *) {
            // Native macOS 26/27 Liquid Glass matching CatQuickHubPanelController.
            let glassView = NSGlassEffectView()
            glassView.style = .regular
            glassView.cornerRadius = cornerRadius
            glassView.tintColor = nil
            glassView.contentView = contentContainer
            glassView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glassView)
            NSLayoutConstraint.activate([
                glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
                glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
                glassView.topAnchor.constraint(equalTo: topAnchor),
                glassView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            layer?.borderWidth = 1
            legacyBackgroundView.material = .popover
            legacyBackgroundView.blendingMode = .behindWindow
            legacyBackgroundView.state = isHidden ? .inactive : .followsWindowActiveState
            legacyBackgroundView.wantsLayer = true
            legacyBackgroundView.layer?.cornerRadius = cornerRadius
            legacyBackgroundView.layer?.cornerCurve = .continuous
            legacyBackgroundView.layer?.masksToBounds = true
            legacyBackgroundView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(legacyBackgroundView)
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contentContainer)
            NSLayoutConstraint.activate([
                legacyBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
                legacyBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
                legacyBackgroundView.topAnchor.constraint(equalTo: topAnchor),
                legacyBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }

        label.alignment = .center
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        valueLabel.alignment = .right
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        minuteLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        stepper.minValue = 5
        stepper.maxValue = 480
        stepper.increment = 5
        stepper.target = self
        stepper.action = #selector(stepperChanged)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.isHidden = true
        imageTitleLabel.alignment = .center
        imageTitleLabel.lineBreakMode = .byTruncatingTail
        imageTitleLabel.maximumNumberOfLines = 1
        imageTitleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        imageTitleLabel.textColor = .labelColor
        imageTitleLabel.isHidden = true
        inputRow.orientation = .horizontal
        inputRow.alignment = .centerY
        inputRow.spacing = 6
        inputRow.addArrangedSubview(valueLabel)
        inputRow.addArrangedSubview(stepper)
        inputRow.addArrangedSubview(minuteLabel)
        primary.bezelStyle = .rounded
        secondary.bezelStyle = .rounded
        primary.font = .systemFont(ofSize: NSFont.systemFontSize)
        secondary.font = .systemFont(ofSize: NSFont.systemFontSize)
        primary.target = self
        secondary.target = self
        primary.action = #selector(primaryTapped)
        secondary.action = #selector(secondaryTapped)

        for view in [label, inputRow, imageView, imageTitleLabel, primary, secondary] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(view)
        }
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        stepper.translatesAutoresizingMaskIntoConstraints = false
        minuteLabel.translatesAutoresizingMaskIntoConstraints = false

        primaryTopToLabel = primary.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8)
        primaryTopToInput = primary.topAnchor.constraint(equalTo: inputRow.bottomAnchor, constant: 8)
        primaryTopToImage = primary.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 8)
        primaryTopToImageTitle = primary.topAnchor.constraint(equalTo: imageTitleLabel.bottomAnchor, constant: 8)
        secondaryTopToLabel = secondary.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8)
        secondaryTopToInput = secondary.topAnchor.constraint(equalTo: inputRow.bottomAnchor, constant: 8)
        secondaryTopToImage = secondary.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 8)
        secondaryTopToImageTitle = secondary.topAnchor.constraint(equalTo: imageTitleLabel.bottomAnchor, constant: 8)
        primaryToSecondary = secondary.leadingAnchor.constraint(equalTo: primary.trailingAnchor, constant: 8)
        primaryTrailingSingle = primary.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12)
        equalButtonWidths = primary.widthAnchor.constraint(equalTo: secondary.widthAnchor)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            inputRow.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 3),
            inputRow.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 42),
            imageView.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 0),
            imageView.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 80),
            imageView.heightAnchor.constraint(equalToConstant: 80),
            imageTitleLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 2),
            imageTitleLabel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            imageTitleLabel.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            primaryTopToLabel,
            primary.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            secondaryTopToLabel,
            primaryToSecondary,
            secondary.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            equalButtonWidths,
            primary.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -11),
            secondary.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -11)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if #unavailable(macOS 26.0) {
            effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
                self?.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            }
        }
    }

    func configure(message: String, primaryTitle: String, secondaryTitle: String?) {
        label.stringValue = message
        primary.title = primaryTitle
        if let secondaryTitle {
            secondary.title = secondaryTitle
            secondary.isHidden = false
            primaryTrailingSingle.isActive = false
            primaryToSecondary.isActive = true
            equalButtonWidths.isActive = true
        } else {
            secondary.title = ""
            secondary.isHidden = true
            primaryToSecondary.isActive = false
            equalButtonWidths.isActive = false
            primaryTrailingSingle.isActive = true
        }
        inputRow.isHidden = true
        imageView.isHidden = true
        imageView.image = nil
        imageTitleLabel.stringValue = ""
        imageTitleLabel.isHidden = true
        primaryTopToInput.isActive = false
        primaryTopToImage.isActive = false
        primaryTopToImageTitle.isActive = false
        primaryTopToLabel.isActive = true
        secondaryTopToInput.isActive = false
        secondaryTopToImage.isActive = false
        secondaryTopToImageTitle.isActive = false
        secondaryTopToLabel.isActive = true
    }

    func configureImage(message: String, image: NSImage?, imageTitle: String?, primaryTitle: String) {
        label.stringValue = message
        primary.title = primaryTitle
        secondary.title = ""
        secondary.isHidden = true
        inputRow.isHidden = true
        imageView.image = image
        imageView.isHidden = image == nil
        let title = imageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        imageTitleLabel.stringValue = title
        imageTitleLabel.isHidden = image == nil || title.isEmpty
        primaryTrailingSingle.isActive = true
        primaryToSecondary.isActive = false
        equalButtonWidths.isActive = false
        primaryTopToLabel.isActive = image == nil
        primaryTopToInput.isActive = false
        primaryTopToImage.isActive = image != nil && imageTitleLabel.isHidden
        primaryTopToImageTitle.isActive = image != nil && !imageTitleLabel.isHidden
        secondaryTopToLabel.isActive = image == nil
        secondaryTopToInput.isActive = false
        secondaryTopToImage.isActive = image != nil && imageTitleLabel.isHidden
        secondaryTopToImageTitle.isActive = image != nil && !imageTitleLabel.isHidden
    }

    func configureInput(message: String, value: String, primaryTitle: String, secondaryTitle: String, minuteUnit: String = "分钟") {
        label.stringValue = message
        minuteLabel.stringValue = minuteUnit
        let rawMinutes = Double(Int(value) ?? Int(stepper.minValue))
        let minutes = (rawMinutes / stepper.increment).rounded() * stepper.increment
        stepper.doubleValue = min(max(minutes, stepper.minValue), stepper.maxValue)
        valueLabel.stringValue = "\(Int(stepper.doubleValue))"
        primary.title = primaryTitle
        secondary.title = secondaryTitle
        inputRow.isHidden = false
        imageView.isHidden = true
        imageView.image = nil
        imageTitleLabel.stringValue = ""
        imageTitleLabel.isHidden = true
        secondary.isHidden = false
        primaryTrailingSingle.isActive = false
        primaryToSecondary.isActive = true
        equalButtonWidths.isActive = true
        primaryTopToLabel.isActive = false
        primaryTopToInput.isActive = true
        primaryTopToImage.isActive = false
        primaryTopToImageTitle.isActive = false
        secondaryTopToLabel.isActive = false
        secondaryTopToInput.isActive = true
        secondaryTopToImage.isActive = false
        secondaryTopToImageTitle.isActive = false
    }

    @objc private func primaryTapped() {
        onPrimary?(inputRow.isHidden ? nil : valueLabel.stringValue)
    }

    @objc private func secondaryTapped() {
        onSecondary?()
    }

    @objc private func stepperChanged() {
        valueLabel.stringValue = "\(Int(stepper.doubleValue))"
    }

}
