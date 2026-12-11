set -e
R=us-east-1; T=SystemsAdministration_Configuration; F=SystemsAdministration_Configuration_Retrieve
ACC=$(aws sts get-caller-identity --query Account --output text); echo "ACC=$ACC"
aws dynamodb create-table --region $R --table-name $T --attribute-definitions AttributeName=systemsadministrationid,AttributeType=S AttributeName=configurationid,AttributeType=S --key-schema AttributeName=systemsadministrationid,KeyType=HASH AttributeName=configurationid,KeyType=RANGE --billing-mode PAY_PER_REQUEST >/dev/null
aws dynamodb wait table-exists --region $R --table-name $T; echo TABLA_OK
python3 - <<'PY'
import boto3
t=boto3.resource("dynamodb",region_name="us-east-1").Table("SystemsAdministration_Configuration")
D=[("SA-001","CFG-001","Server Administration","SRV-CORE-BANKING-01","Hardware/Software","Actualizar parametros de memoria del servidor de core bancario","JVM Heap Size","16 GB","Aplicado correctamente","Completed","2026-11-20","TI - Infraestructura"),
("SA-001","CFG-002","Network Administration","FW-PERIMETRAL-02","Security","Actualizar reglas del firewall perimetral para canal movil","Firewall Rule Set","v3.4 - puerto 443 abierto a API Gateway","Pendiente de validacion","In Progress","2026-12-05","TI - Seguridad"),
("SA-002","CFG-001","Database Administration","DB-CLIENTES-PROD","Performance","Ajustar pool de conexiones de la base de datos de clientes","Max Connections","500","Aplicado correctamente","Completed","2026-11-28","TI - Base de Datos"),
("SA-003","CFG-010","Application Administration","APP-BANCA-MOVIL","Software","Configurar version minima soportada de la app movil","Min App Version","2.8.0","Programado","Scheduled","2026-12-15","TI - Canales Digitales")]
K=["systemsadministrationid","configurationid","SystemsAdministrationProcedureType","SystemReference","ConfigurationType","ConfigurationTaskDescription","ConfigurationParameterType","ConfigurationParameterValue","ConfigurationTaskResult","ConfigurationStatus","ConfigurationDate","EmployeeBusinessUnitReference"]
for d in D: t.put_item(Item=dict(zip(K,d)))
print("DATOS_OK")
PY
mkdir -p /tmp/lf && cd /tmp/lf
cat > lambda_function.py <<'PY'
"""
Lambda: SystemsAdministration_Configuration_Retrieve
BIAN v12 - Business Support / IT Management / Systems Administration
Behavior Qualifier: Configuration
GET /SystemsAdministration/{systemsadministrationid}/Configuration/{configurationid}/Retrieve
"""
import json
import os
from decimal import Decimal

import boto3

TABLE_NAME = os.environ.get("TABLE_NAME", "SystemsAdministration_Configuration")
dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(TABLE_NAME)

HEADERS = {
    "Content-Type": "application/json",
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET,OPTIONS",
}


def _json_default(o):
    if isinstance(o, Decimal):
        return int(o) if o % 1 == 0 else float(o)
    raise TypeError


def _resp(code, body):
    return {"statusCode": code, "headers": HEADERS,
            "body": json.dumps(body, default=_json_default, ensure_ascii=False)}


def lambda_handler(event, context):
    params = (event or {}).get("pathParameters") or {}
    sa_id = (params.get("systemsadministrationid") or "").strip()
    cfg_id = (params.get("configurationid") or "").strip()

    if not sa_id or not cfg_id:
        return _resp(400, {"error": "Faltan parametros: systemsadministrationid y configurationid"})

    try:
        result = table.get_item(Key={"systemsadministrationid": sa_id,
                                     "configurationid": cfg_id})
    except Exception as e:  # error de AWS / permisos
        return _resp(500, {"error": "Error al consultar DynamoDB", "detalle": str(e)})

    item = result.get("Item")
    if not item:
        return _resp(404, {"error": "Configuration no encontrada",
                           "systemsadministrationid": sa_id,
                           "configurationid": cfg_id})
    return _resp(200, item)
PY
rm -f f.zip; python3 -c "import zipfile;z=zipfile.ZipFile('f.zip','w');z.write('lambda_function.py');z.close()"
aws lambda create-function --region $R --function-name $F --runtime python3.12 --handler lambda_function.lambda_handler --role arn:aws:iam::$ACC:role/LabRole --zip-file fileb://f.zip --environment Variables={TABLE_NAME=$T} >/dev/null
aws lambda wait function-active --region $R --function-name $F; echo LAMBDA_OK
API=$(aws apigateway create-rest-api --region $R --name BIAN-SystemsAdministration-API --endpoint-configuration types=REGIONAL --query id --output text)
P=$(aws apigateway get-resources --region $R --rest-api-id $API --query 'items[0].id' --output text)
for part in SystemsAdministration '{systemsadministrationid}' Configuration '{configurationid}' Retrieve; do
  P=$(aws apigateway create-resource --region $R --rest-api-id $API --parent-id $P --path-part "$part" --query id --output text)
done
aws apigateway put-method --region $R --rest-api-id $API --resource-id $P --http-method GET --authorization-type NONE >/dev/null
aws apigateway put-integration --region $R --rest-api-id $API --resource-id $P --http-method GET --type AWS_PROXY --integration-http-method POST --uri arn:aws:apigateway:$R:lambda:path/2015-03-31/functions/arn:aws:lambda:$R:$ACC:function:$F/invocations >/dev/null
aws lambda add-permission --region $R --function-name $F --statement-id apigw --action lambda:InvokeFunction --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$R:$ACC:$API/*/GET/*" >/dev/null
aws apigateway create-deployment --region $R --rest-api-id $API --stage-name prod >/dev/null
URL="https://$API.execute-api.$R.amazonaws.com/prod"; echo "INVOKE_URL=$URL"
sleep 5
for p in SA-001/Configuration/CFG-002 SA-009/Configuration/CFG-001; do echo "== $p"; curl -s -w "  [HTTP %{http_code}]\n" "$URL/SystemsAdministration/$p/Retrieve"; done
