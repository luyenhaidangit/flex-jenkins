// Bảng điều khiển kiểm tra & chuẩn hoá Host Ubuntu trực quan theo từng Stage trên Jenkins (folder Hạ tầng).
// Mặc định (kể cả lịch chạy tự động hàng ngày): CHỈ ĐỌC & KIỂM TRA, không sửa máy chủ; mục nào chưa đạt thì đánh dấu Stage cảnh báo
// nhưng vẫn chạy hết các Stage sau để bạn nhìn trọn vẹn bức tranh sức khoẻ máy chủ trong một lần chạy.
// Khi cần thiết lập Swap 4 GiB hoặc dọn cache Docker trên ổ 38 GB: bấm Build with Parameters và bật tham số tương ứng.
// Thao tác lên host đi qua SSH bằng tài khoản flex-ops (không phải root) với credential host-ops-*; xem setup/05-init-host-ops.sh.
pipeline {
    agent { label 'master' }

    options {
        disableConcurrentBuilds()
        timestamps()
        ansiColor('xterm')
        buildDiscarder(logRotator(numToKeepStr: '30'))
        skipDefaultCheckout(true)
        timeout(time: 15, unit: 'MINUTES')
    }

    triggers {
        cron('H 2 * * *')
    }

    parameters {
        booleanParam(
            name: 'APPLY_SWAP',
            defaultValue: false,
            description: 'Tạo /swapfile 4 GiB, ghi /etc/fstab và đặt vm.swappiness=10 trên Host Ubuntu (mặc định tắt = chỉ kiểm tra)'
        )
        booleanParam(
            name: 'PRUNE_DOCKER',
            defaultValue: false,
            description: 'Dọn Docker image không dùng (>7 ngày) và build cache dư (giữ lại 5 GB, tuyệt đối không đụng volume)'
        )
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('0. Cập nhật checkout và áp dụng swap nếu được chọn') {
            steps {
                script {
                    if (params.APPLY_SWAP) {
                        hostOps('bootstrap apply')
                    } else {
                        catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                            hostOps('bootstrap check')
                        }
                    }
                }
            }
        }

        stage('1. Host & Memory') {
            steps {
                hostOps('memory')
            }
        }

        stage('2. Swap 4GB & Sysctl') {
            when { expression { !params.APPLY_SWAP } }
            steps {
                catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                    hostOps('swap-check')
                }
            }
        }

        stage('3. Disk & Docker Cache') {
            steps {
                script {
                    if (params.PRUNE_DOCKER) {
                        hostOps('disk-prune')
                    } else {
                        catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                            hostOps('disk-check')
                        }
                    }
                }
            }
        }

        stage('4. Platform Health') {
            steps {
                catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                    hostOps('health')
                }
            }
        }
    }
}

def hostOps(String action) {
    def parts = action.tokenize(' ')
    def shared = load 'shared/host-ops/hostOps.groovy'
    shared.run(parts[0], parts.drop(1))
}
