from kfp import dsl, compiler
from kfp import Client

@dsl.component(
    base_image="python:3.10-slim",
    packages_to_install=["redis", "mlflow"]
)
def run_ml_workflow():
    import redis
    import mlflow

    # 1. Connect to the Online Store (Redis) via K8s internal DNS
    r = redis.Redis(host="redis-master.data.svc.cluster.local", port=6379)
    keys = r.dbsize()
    print(f"Connected to Redis. Found {keys} features in the online store.")

    # 2. Connect to MLflow via K8s internal DNS
    mlflow.set_tracking_uri("http://mlflow.data.svc.cluster.local:5000")
    
    with mlflow.start_run(run_name="kfp_infra_verification"):
        mlflow.log_metric("features_in_store", keys)
        print("Logged metric to MLflow successfully.")

@dsl.pipeline(name="fti-verification-pipeline")
def my_pipeline():
    run_ml_workflow()

if __name__ == "__main__":
    # Compile to YAML
    compiler.Compiler().compile(my_pipeline, package_path="pipeline.yaml")
    
    # Submit to the KFP API via the port-forward
    client = Client(host="http://localhost:8888")
    run = client.create_run_from_pipeline_package("pipeline.yaml", arguments={})
    print(f"Run submitted! View it at: http://<VM-IP>:8080/#/runs")