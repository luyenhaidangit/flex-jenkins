pipeline {
    agent { label 'master' }

    options {
        disableConcurrentBuilds()
        timestamps()
        ansiColor('xterm')
        buildDiscarder(logRotator(numToKeepStr: '30'))
        skipDefaultCheckout(true)
        timeout(time: 25, unit: 'MINUTES')
    }

    parameters {
        string(name: 'SERVICE', defaultValue: '', trim: true,
            description: 'Tên service trong project flex-platform đã được phép triển khai.')
        choice(name: 'DEPLOY_MODE', choices: ['PULL_IMAGE', 'BUILD_ON_SERVER'],
            description: 'Lấy image đã khai báo hoặc build theo commit nguồn đã ghim trên host.')
    }

    stages {
        stage('Xác thực yêu cầu') {
            steps {
                script {
                    if (!(params.SERVICE ==~ /[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}/)) {
                        error('SERVICE bắt buộc và phải là tên service hợp lệ.')
                    }
                    if (!(params.DEPLOY_MODE in ['PULL_IMAGE', 'BUILD_ON_SERVER'])) {
                        error('DEPLOY_MODE không hợp lệ.')
                    }
                    currentBuild.description = "${params.SERVICE} · ${params.DEPLOY_MODE}"
                    def actor = currentBuild.getBuildCauses('hudson.model.Cause$UserIdCause')
                        .collect { it.userId?.toString() }
                        .findAll { it && it != 'null' }
                        .join(', ')
                    echo "Lượt chạy #${env.BUILD_NUMBER}, người khởi tạo: ${actor ?: 'xem nguyên nhân trong lịch sử Jenkins'}"
                }
            }
        }

        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Triển khai trên host') {
            steps {
                script {
                    def hostRunner = load 'shared/host-runner/hostRunner.groovy'
                    hostRunner.run('compose-deploy', [params.SERVICE, params.DEPLOY_MODE])
                }
            }
        }
    }
}
