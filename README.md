<img width="3128" height="798" alt="architecture" src="https://github.com/user-attachments/assets/08b8d675-b257-49b0-800d-e69fb935fe5e" />

![Architecture](architecture.png)

- **ALB**: receives incoming orders and spreads them across API tasks
- **API service (ECS Fargate)**: validates orders and puts them on the queue
- **SQS + dead-letter queue**: buffers traffic spikes; failed orders are kept, not lost
- **Worker service (ECS Fargate)**: reads orders and saves them to DynamoDB
- **CloudWatch alarm, EventBridge, Lambda, Bedrock**: detect a problem and email an AI-written summary of the likely cause

