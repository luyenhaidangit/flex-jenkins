// Kết nối SSH ra máy chủ Host Ubuntu (ngoài container Jenkins) bằng tài khoản flex-ops để chạy lệnh.
// Đối số được truyền qua biến môi trường và trích dẫn trong shell.
def run(String commandLine) {
    def parts = (commandLine ?: '').tokenize(' ')
    if (!parts) {
        error('Thiếu hành động host.')
    }
    run(parts[0], parts.drop(1))
}

def run(String action, List<String> args) {
    args = args ?: []
    if (!(action ==~ /[a-z][a-z0-9-]*/) || args.size() > 2 || args.any { !(it ==~ /[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}/) }) {
        error('Hành động hoặc đối số host không hợp lệ.')
    }
    withHostCredentials {
        withEnv(["HOST_ACTION=${action}", "HOST_ARG_COUNT=${args.size()}",
                 "HOST_ARG_1=${args.size() > 0 ? args[0] : ''}", "HOST_ARG_2=${args.size() > 1 ? args[1] : ''}"]) {
            sh '''
                case "$HOST_ARG_COUNT" in
                    0) bash shared/host-runner/run-on-host.sh "$HOST_ACTION" ;;
                    1) bash shared/host-runner/run-on-host.sh "$HOST_ACTION" "$HOST_ARG_1" ;;
                    2) bash shared/host-runner/run-on-host.sh "$HOST_ACTION" "$HOST_ARG_1" "$HOST_ARG_2" ;;
                esac
            '''
        }
    }
}

def withHostCredentials(Closure body) {
    withCredentials([
        sshUserPrivateKey(credentialsId: 'host-ops-ssh', keyFileVariable: 'HOST_OPS_KEY', usernameVariable: 'HOST_OPS_USER'),
        string(credentialsId: 'host-ops-host', variable: 'HOST_OPS_HOST'),
        string(credentialsId: 'host-ops-port', variable: 'HOST_OPS_PORT'),
        string(credentialsId: 'host-ops-known-host', variable: 'HOST_OPS_KNOWN_HOST')
    ]) {
        body()
    }
}
return this
