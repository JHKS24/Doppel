import Darwin

enum LocalSocketAccept {
    static func next(stopped: () -> Bool, accept: () -> Int32) -> Int32 {
        while !stopped() {
            let client = accept()
            if client >= 0 { return client }
            guard errno == EINTR || errno == ECONNABORTED else { return -1 }
        }
        return -1
    }
}
