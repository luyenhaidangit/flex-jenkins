pipeline {
    agent { label 'master' }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 30, unit: 'MINUTES')
    }
    parameters {
        string(name: 'CI_BUILD', defaultValue: '', description: 'Số build của database/flex-database-ci')
        choice(name: 'TARGET', choices: ['DEV', 'TEST', 'STAGING', 'PROD'], description: 'Môi trường database đã cấu hình')
        choice(name: 'MODE', choices: ['PREVIEW', 'UPDATE', 'RECONCILE', 'RESUME'], description: 'Chọn hành động cần thực hiện')
    }
    stages {
        stage('Lấy gói đã kiểm thử') {
            steps {
                deleteDir()
                checkout scm
                script {
                    if (!(params.CI_BUILD ==~ /[1-9][0-9]*/)) {
                        error('CI_BUILD phải là số build CI hợp lệ.')
                    }
                }
                copyArtifacts projectName: '/database/flex-database-ci', selector: specific(params.CI_BUILD),
                    filter: 'release/migrations.tar,release/release.json', fingerprintArtifacts: true
                dir('database') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-database.git'
                }
                sh 'bash pipelines/database/prepare-release.sh'
            }
        }
        stage('Xem trước') {
            steps {
                script { runDatabase('PREVIEW') }
                archiveArtifacts artifacts: 'evidence/preview*', fingerprint: true
            }
        }
        stage('Phê duyệt') {
            when { expression { params.MODE in ['RECONCILE', 'RESUME'] || (params.MODE == 'UPDATE' && params.TARGET != 'DEV') } }
            steps {
                input message: "Xác nhận ${params.MODE} trên ${params.TARGET} với gói CI ${params.CI_BUILD}. Kiểm tra log xem trước và định danh artifact trước khi tiếp tục."
            }
        }
        stage('Nâng cấp và xác minh') {
            when { expression { params.MODE != 'PREVIEW' } }
            steps {
                script { runDatabase(params.MODE) }
            }
        }
    }
    post {
        always {
            sh 'mkdir -p evidence'
            writeJSON file: 'evidence/jenkins-build.json', json: [
                result: currentBuild.currentResult, build: env.BUILD_TAG, ciBuild: params.CI_BUILD,
                target: params.TARGET, database: 'flex_core', mode: params.MODE
            ]
            archiveArtifacts artifacts: 'evidence/*', fingerprint: true
        }
    }
}

def runDatabase(String action) {
    withEnv(["DEPLOY_MODE=${action}", "DEPLOY_TARGET=${params.TARGET}", "RELEASE_BUILD=${params.CI_BUILD}"]) {
        if (params.TARGET == 'DEV') {
            sh 'bash pipelines/database/deploy.sh'
        } else {
            withCredentials([usernamePassword(credentialsId: "flex-db-${params.TARGET.toLowerCase()}-migrator",
                usernameVariable: 'DB_USERNAME', passwordVariable: 'DB_PASSWORD')]) {
                sh 'bash pipelines/database/deploy.sh'
            }
        }
    }
}
