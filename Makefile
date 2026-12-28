.PHONY: up down logs verify bench valkey-info validate

up:
	docker compose up --build -d

down:
	docker compose down

logs:
	docker compose logs -f

verify:
	GW=$${GW:-http://localhost:8080} ./scripts/verify.sh

bench:
	GW=$${GW:-http://localhost:8080} ./scripts/benchmark.sh

valkey-info:
	docker compose exec valkey valkey-cli FT.INFO semantic_cache_idx | grep -A1 num_docs
	docker compose exec valkey valkey-cli --scan --pattern 'semantic-cache:*' | head

validate:
	bash -n deploy/cloud-run/infra-setup.sh scripts/verify.sh scripts/benchmark.sh
	docker compose config -q