<?php

namespace App\Services\Commerce;

use Illuminate\Support\Facades\DB;

final class CheckoutCalculation
{
    public function calculate(int $actor, array $items, string $payment, ?int $party = null, string $channel = 'SHOP', ?int $brand = null): array
    {
        $arguments = [$actor, $this->json($items), $party, $channel];
        $statement = 'EXEC dbo.sp_GetCommerceCheckoutGroups ?,?,?,?';
        if ($brand !== null) {
            $statement .= ',?';
            $arguments[] = $brand;
        }
        [$groups, $lines] = DB::selectResultSets($statement, $arguments);
        $orders = [];
        foreach ($groups as $group) {
            $rows = array_values(array_filter($lines, fn ($line) => $line->BrandID === $group->BrandID));
            $brandItems = array_map(fn ($line) => [
                'productId' => (int) $line->ProductID, 'unitId' => (int) $line->UnitID, 'quantity' => (int) $line->Quantity,
            ], $rows);
            $payload = $this->json($brandItems);
            [$priceRows, $units] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?,?,?,?,?', [
                $actor, null, null, null, null, $group->CustomerPartyID, $payload, $channel, 1, $group->BrandID,
            ]);
            $prices = [];
            $packages = [];
            foreach ($priceRows as $price) {
                $product = (int) $price->ProductID;
                unset($price->ProductID);
                $prices[$product] = $price;
            }
            foreach ($units as $unit) {
                $packages[$unit->ProductID][$unit->Position] = $unit->PackageSaleAmount;
            }
            $complete = true;
            $discountItems = [];
            foreach ($rows as $index => $row) {
                $row->UnitPrice = $packages[$row->ProductID][$row->Position] ?? null;
                $row->Price = $prices[$row->ProductID] ?? null;
                $complete = $complete && $row->UnitPrice !== null;
                $discountItems[] = $brandItems[$index] + ['unitPrice' => $row->UnitPrice];
            }
            [$awards, $giftParticipation] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?,?', [
                $actor, $group->CustomerPartyID, $group->BrandID, null, $payload, $payment, $channel,
            ]);
            $discounts = $allocations = $financial = [];
            $summary = null;
            if ($complete) {
                [$discounts, $allocations, $financial, $totals] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceDiscounts ?,?,?,?,?,?,?', [
                    $actor, $group->CustomerPartyID, $group->BrandID, null, $payment, $this->json($discountItems), $channel,
                ]);
                $summary = $totals[0] ?? null;
                $complete = $summary !== null;
            }
            $orders[] = ['group' => $group, 'items' => $brandItems, 'lines' => $rows, 'awards' => $awards,
                'discounts' => $discounts, 'allocations' => $allocations, 'financial' => $financial,
                'summary' => $summary, 'complete' => $complete];
            if ($channel !== 'SHOP') {
                $orders[array_key_last($orders)]['giftParticipation'] = $giftParticipation;
            }
        }

        return $orders;
    }

    private function json(array $items): string
    {
        return json_encode($items, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
    }
}
