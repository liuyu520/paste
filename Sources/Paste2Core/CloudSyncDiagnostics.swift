import Foundation

public struct CloudFileTransferState: Sendable {
    public var isCloudFile: Bool
    public var isUploaded: Bool?
    public var isUploading: Bool
    public var error: String?

    public init(isCloudFile: Bool, isUploaded: Bool? = nil, isUploading: Bool = false, error: String? = nil) {
        self.isCloudFile = isCloudFile; self.isUploaded = isUploaded
        self.isUploading = isUploading; self.error = error
    }

    public static func read(_ url: URL) throws -> Self {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey])
        return Self(isCloudFile: values.isUbiquitousItem == true, isUploaded: values.ubiquitousItemIsUploaded,
                    isUploading: values.ubiquitousItemIsUploading == true,
                    error: values.ubiquitousItemUploadingError?.localizedDescription)
    }
}

public struct CloudUploadSummary: Sendable {
    public var fileCount = 0
    public var uploadedCount = 0
    public var pendingCount = 0
    public var unknownCount = 0
    public var errors: [String] = []
    public var allUploaded: Bool { fileCount > 0 && uploadedCount == fileCount && errors.isEmpty }

    mutating func include(_ state: CloudFileTransferState) {
        fileCount += 1
        if let error = state.error { errors.append(error) }
        if !state.isCloudFile || state.isUploaded == nil { unknownCount += 1 }
        else if state.isUploaded == true && !state.isUploading && state.error == nil { uploadedCount += 1 }
        else { pendingCount += 1 }
    }
}

public struct CloudSyncPeerStatus: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var pendingCount: Int
    public var error: String?
    public var waitingForIndex = false
    public var status: String {
        if error != nil { return "失败，下次重试" }
        if waitingForIndex { return "等待设备索引下载" }
        return pendingCount > 0 ? "等待下载或接收 \(pendingCount) 条" : "已检查"
    }
}
