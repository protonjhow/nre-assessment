ui = true
disable_mlock = "true"

api_addr = "https://vault.problemofnetwork.com:8200"

storage "file" {
  path    = "/vault/file"
}

listener "tcp" {
  address       = "[::]:8200"
  tls_cert_file = "/vault/certs/server.crt"
  tls_key_file  = "/vault/certs/server.key"
}
