#!/usr/bin/env bash
# "Customer brings own CA": the customer's root CA lives OFFLINE (here: a folder outside the cluster,
# gitignored). The customer signs an intermediate for this site; only the intermediate's key and the
# root's *certificate* are imported. The root key never touches the cluster.
set -euo pipefail
cd "$(dirname "$0")/.."
D=secrets/customer-pki; mkdir -p $D; chmod 700 $D
if [ ! -f $D/root.key ]; then
  openssl ecparam -name secp384r1 -genkey -noout -out $D/root.key
  openssl req -x509 -new -key $D/root.key -sha384 -days 7300 -subj "/O=Example Utility/CN=Example Utility Root CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" -out $D/root.crt
  echo "customer root CA created (offline): $D/root.crt"
fi
if [ ! -f $D/site.key ]; then
  openssl ecparam -name prime256v1 -genkey -noout -out $D/site.key
  openssl req -new -key $D/site.key -subj "/O=Example Utility/OU=Control Centre Site Lab/CN=Example Utility Control Centre Intermediate CA" -out $D/site.csr
  printf 'basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n' > $D/site.ext
  openssl x509 -req -in $D/site.csr -CA $D/root.crt -CAkey $D/root.key -CAcreateserial -days 730 -sha384 -extfile $D/site.ext -out $D/site.crt
  echo "site intermediate signed by the customer root (offline)"
fi
kubectl -n cert-manager create secret generic customer-site-intermediate --type=kubernetes.io/tls \
  --from-file=tls.crt=$D/site.crt --from-file=tls.key=$D/site.key --from-file=ca.crt=$D/root.crt \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "imported: intermediate cert+key and the customer ROOT CERT (no root key) -> cert-manager/customer-site-intermediate"
kubectl apply -f - >/dev/null <<'YAML'
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: customer-site-ca}
spec: {ca: {secretName: customer-site-intermediate}}
YAML
kubectl wait clusterissuer customer-site-ca --for=condition=Ready --timeout=60s >/dev/null
kubectl get clusterissuer customer-site-ca
