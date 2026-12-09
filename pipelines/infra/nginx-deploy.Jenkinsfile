// Áp dụng thay đổi Nginx trên Host Ubuntu từ Jenkins (folder Hạ tầng). Chạy tay (Build with Parameters) sau khi push main.
// MODE: static = chỉ git pull (đủ khi chỉ đổi html/); reload = nginx -t + nginx -s reload (đổi sites/ hoặc snippets/, không gián đoạn);
//       recreate = restart.sh nginx (bắt buộc khi đổi default.conf, docker-compose.nginx.yml hoặc NGINX_ENV; gián đoạn ngắn).
// Thao tác lên host đi qua SSH bằng tài khoản flex-ops (không phải root) với credential host-ops-*; xem setup/05-init-host-ops.sh.
pipeline {
    agent { label 'master' }

    options {
        disableConcurrentBuilds()
        timestamps()
        ansiColor('xterm')
        buildDiscarder(logRotator(numToKeepStr: '30'))
        skipDefaultCheckout(true)
        timeout(time: 10, unit: 'MINUTES')
    }

    parameters {
        choice(
            name: 'MODE',
            choices: ['static', 'reload', 'recreate'],
            description: 'static: chỉ git pull (đổi html/). reload: nginx -t rồi reload (đổi sites/, snippets/). recreate: tạo lại container Nginx (đổi default.conf, docker-compose.nginx.yml, NGINX_ENV; gián đoạn ngắn).'
        )
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Pull flex-environment') {
            steps {
                script {
                    hostOps('git-pull')
                }
            }
        }

        stage('Apply Nginx') {
            steps {
                script {
                    if (!(params.MODE in ['static', 'reload', 'recreate'])) {
                        error('MODE không hợp lệ.')
                    }
                    hostOps("nginx-apply ${params.MODE}")
                }
            }
        }

        stage('Smoke Test') {
            steps {
                script {
                    hostOps('nginx-smoke')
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
