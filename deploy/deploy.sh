set -e
R=us-east-1; export AWS_DEFAULT_REGION=$R
T=SystemsAdministration_Configuration
F=SystemsAdministration_Configuration_Retrieve
ACC=$(aws sts get-caller-identity --query Account --output text); echo "Cuenta: $ACC"
aws dynamodb create-table --table-name $T --attribute-definitions AttributeName=systemsadministrationid,AttributeType=S AttributeName=configurationid,AttributeType=S --key-schema AttributeName=systemsadministrationid,KeyType=HASH AttributeName=configurationid,KeyType=RANGE --billing-mode PAY_PER_REQUEST >/dev/null 2>&1 || echo "tabla ya existe"
aws dynamodb wait table-exists --table-name $T
python3 - <<'PY'
import boto3
t=boto3.resource("dynamodb").Table("SystemsAdministration_Configuration")
D=[("SA-001","CFG-001","Server Administration","SRV-CORE-BANKING-01","Hardware/Software","Actualizar parametros de memoria del servidor de core bancario","JVM Heap Size","16 GB","Aplicado correctamente","Completed","2026-11-20","TI - Infraestructura"),
("SA-001","CFG-002","Network Administration","FW-PERIMETRAL-02","Security","Actualizar reglas del firewall perimetral para canal movil","Firewall Rule Set","v3.4 - puerto 443 abierto a API Gateway","Pendiente de validacion","In Progress","2026-12-05","TI - Seguridad"),
("SA-002","CFG-001","Database Administration","DB-CLIENTES-PROD","Performance","Ajustar pool de conexiones de la base de datos de clientes","Max Connections","500","Aplicado correctamente","Completed","2026-11-28","TI - Base de Datos"),
("SA-003","CFG-010","Application Administration","APP-BANCA-MOVIL","Software","Configurar version minima soportada de la app movil","Min App Version","2.8.0","Programado","Scheduled","2026-12-15","TI - Canales Digitales")]
K=["systemsadministrationid","configurationid","SystemsAdministrationProcedureType","SystemReference","ConfigurationType","ConfigurationTaskDescription","ConfigurationParameterType","ConfigurationParameterValue","ConfigurationTaskResult","ConfigurationStatus","ConfigurationDate","EmployeeBusinessUnitReference"]
for d in D: t.put_item(Item=dict(zip(K,d))); print("item",d[0],d[1])
PY
# rol: LabRole si existe (AWS Academy), si no se crea uno
ROLE=$(aws iam get-role --role-name LabRole --query Role.Arn --output text 2>/dev/null || true)
if [ -z "$ROLE" ]; then
  aws iam create-role --role-name ConfigBIANLambdaRole --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null 2>&1 || true
  aws iam attach-role-policy --role-name ConfigBIANLambdaRole --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  aws iam attach-role-policy --role-name ConfigBIANLambdaRole --policy-arn arn:aws:iam::aws:policy/AmazonDynamoDBReadOnlyAccess
  ROLE=arn:aws:iam::$ACC:role/ConfigBIANLambdaRole; sleep 12
fi
echo "Rol: $ROLE"
mkdir -p ~/lf && cd ~/lf
cat > lambda_function.py <<'PY'
import json, os
from decimal import Decimal
import boto3
table = boto3.resource("dynamodb").Table(os.environ.get("TABLE_NAME", "SystemsAdministration_Configuration"))
H = {"Content-Type": "application/json", "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Methods": "GET,OPTIONS"}
def _d(o):
    if isinstance(o, Decimal): return int(o) if o % 1 == 0 else float(o)
    raise TypeError
def _r(c, b): return {"statusCode": c, "headers": H, "body": json.dumps(b, default=_d, ensure_ascii=False)}
def lambda_handler(event, context):
    p = (event or {}).get("pathParameters") or {}
    sa = (p.get("systemsadministrationid") or "").strip(); cf = (p.get("configurationid") or "").strip()
    if not sa or not cf: return _r(400, {"error": "Faltan parametros: systemsadministrationid y configurationid"})
    try: res = table.get_item(Key={"systemsadministrationid": sa, "configurationid": cf})
    except Exception as e: return _r(500, {"error": "Error al consultar DynamoDB", "detalle": str(e)})
    it = res.get("Item")
    if not it: return _r(404, {"error": "Configuration no encontrada", "systemsadministrationid": sa, "configurationid": cf})
    return _r(200, it)
PY
python3 -c "import zipfile;z=zipfile.ZipFile('f.zip','w');z.write('lambda_function.py');z.close()"
aws lambda create-function --function-name $F --runtime python3.12 --handler lambda_function.lambda_handler --role $ROLE --zip-file fileb://f.zip --environment Variables={TABLE_NAME=$T} >/dev/null 2>&1 || aws lambda update-function-code --function-name $F --zip-file fileb://f.zip >/dev/null
aws lambda wait function-active-v2 --function-name $F
LARN=$(aws lambda get-function --function-name $F --query Configuration.FunctionArn --output text)
API=$(aws apigateway create-rest-api --name BIAN-SystemsAdministration-API --endpoint-configuration types=REGIONAL --query id --output text)
P=$(aws apigateway get-resources --rest-api-id $API --query 'items[0].id' --output text)
for part in SystemsAdministration '{systemsadministrationid}' Configuration '{configurationid}' Retrieve; do
  P=$(aws apigateway create-resource --rest-api-id $API --parent-id $P --path-part "$part" --query id --output text)
done
aws apigateway put-method --rest-api-id $API --resource-id $P --http-method GET --authorization-type NONE >/dev/null
aws apigateway put-integration --rest-api-id $API --resource-id $P --http-method GET --type AWS_PROXY --integration-http-method POST --uri arn:aws:apigateway:$R:lambda:path/2015-03-31/functions/$LARN/invocations >/dev/null
aws lambda add-permission --function-name $F --statement-id apigw-$API --action lambda:InvokeFunction --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$R:$ACC:$API/*/GET/*" >/dev/null
aws apigateway create-deployment --rest-api-id $API --stage-name prod >/dev/null
URL=https://$API.execute-api.$R.amazonaws.com/prod
sleep 5
echo; echo "=== PRUEBAS ==="
curl -s $URL/SystemsAdministration/SA-001/Configuration/CFG-002/Retrieve; echo
curl -s -o /dev/null -w "404 test -> %{http_code}\n" $URL/SystemsAdministration/SA-009/Configuration/CFG-001/Retrieve
echo; echo "INVOKE_URL=$URL"
