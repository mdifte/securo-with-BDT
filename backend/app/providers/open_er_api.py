import logging
from datetime import date
from decimal import Decimal

import httpx

from app.providers.base import FxRateProvider

logger = logging.getLogger(__name__)

OPEN_ER_API_URL = "https://open.er-api.com/v6/latest/USD"
JSDELIVR_LATEST_URL = "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.json"
PAGES_DEV_LATEST_URL = "https://latest.currency-api.pages.dev/v1/currencies/usd.json"

JSDELIVR_HISTORICAL_URL = "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@{date_str}/v1/currencies/usd.json"
PAGES_DEV_HISTORICAL_URL = "https://{date_str}.currency-api.pages.dev/v1/currencies/usd.json"


class OpenErApiProvider(FxRateProvider):
    """Free FX rate provider using ExchangeRate-API (open.er-api.com) with currency-api fallbacks.

    No API key required.
    """

    @property
    def name(self) -> str:
        return "open_er_api"

    async def fetch_latest(self) -> dict[str, Decimal]:
        """Fetch latest exchange rates with USD as the base currency."""
        headers = {"User-Agent": "Securo/1.0"}
        async with httpx.AsyncClient(timeout=30, headers=headers) as client:
            # 1. Primary: open.er-api.com
            try:
                resp = await client.get(OPEN_ER_API_URL)
                if resp.status_code == 200:
                    data = resp.json()
                    rates = data.get("rates", {})
                    if rates:
                        return {code.upper(): Decimal(str(rate)) for code, rate in rates.items()}
            except Exception as e:
                logger.warning("open.er-api.com latest fetch failed (%s), trying fallbacks", e)

            # 2. Secondary fallback: jsdelivr currency-api
            try:
                resp = await client.get(JSDELIVR_LATEST_URL)
                if resp.status_code == 200:
                    data = resp.json()
                    rates = data.get("usd", {})
                    if rates:
                        return {code.upper(): Decimal(str(rate)) for code, rate in rates.items()}
            except Exception as e:
                logger.warning("jsdelivr currency-api latest fetch failed (%s)", e)

            # 3. Tertiary fallback: pages.dev currency-api
            try:
                resp = await client.get(PAGES_DEV_LATEST_URL)
                if resp.status_code == 200:
                    data = resp.json()
                    rates = data.get("usd", {})
                    if rates:
                        return {code.upper(): Decimal(str(rate)) for code, rate in rates.items()}
            except Exception as e:
                logger.warning("pages.dev currency-api latest fetch failed (%s)", e)

        raise RuntimeError("Failed to fetch latest FX rates from all free providers")

    async def fetch_historical(self, target_date: date) -> dict[str, Decimal]:
        """Fetch historical exchange rates for a given date."""
        date_str = target_date.strftime("%Y-%m-%d")
        headers = {"User-Agent": "Securo/1.0"}
        async with httpx.AsyncClient(timeout=30, headers=headers) as client:
            # 1. Try jsdelivr currency-api for target date
            try:
                url = JSDELIVR_HISTORICAL_URL.format(date_str=date_str)
                resp = await client.get(url)
                if resp.status_code == 200:
                    data = resp.json()
                    rates = data.get("usd", {})
                    if rates:
                        return {code.upper(): Decimal(str(rate)) for code, rate in rates.items()}
            except Exception as e:
                logger.warning("jsdelivr historical fetch for %s failed (%s)", date_str, e)

            # 2. Try pages.dev fallback for target date
            try:
                url = PAGES_DEV_HISTORICAL_URL.format(date_str=date_str)
                resp = await client.get(url)
                if resp.status_code == 200:
                    data = resp.json()
                    rates = data.get("usd", {})
                    if rates:
                        return {code.upper(): Decimal(str(rate)) for code, rate in rates.items()}
            except Exception as e:
                logger.warning("pages.dev historical fetch for %s failed (%s)", date_str, e)

        # 3. Fallback to latest rates
        logger.warning(
            "Historical FX rate fetch for %s failed from all sources; falling back to latest rates",
            date_str,
        )
        return await self.fetch_latest()