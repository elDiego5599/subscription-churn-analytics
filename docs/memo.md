# Subscription churn and recurring revenue recovery

To: Subscription growth and retention leadership  
From: Diego Angarita  
Dataset: KKBox WSDM 2017 anonymized billing and listening logs (2015-01 to 2017-02 complete window; 2016-01 to 2017-02 clean revenue baseline; currency: NTD)

## Summary

From January 2016 through February 2017 (14 complete months), ending MRR grew 26.2% from 120.5M NTD to 152.1M NTD, and the monthly MRR bridge reconciled with a 0.00 NTD residual. Over the same period, churn removed 98.4M NTD of MRR, an average of 7.03M NTD per month (5.30% weighted monthly gross MRR churn).

Voluntary and manual exits accounted for 77.7% of clean-window churned MRR: 47.2M NTD from manual non-renewals (48.0%) and 29.2M NTD from explicit cancellations (29.7%). Passive auto-renew lapses accounted for 19.3% (19.0M NTD, including an 11.8M NTD spike in March 2016), and `other` accounted for 3.0% (2.9M NTD). The largest recoverable pools sit in manual renewals, preventable billing lapses, and first-month or trial churn.

## Findings

### Tenure and renewal curves

Across 26 paid acquisition cohorts (1,236,007 members, excluding pre-2015 left-censored legacy accounts), active cohort retention fell 14.6% in Month 1 to 85.4% across 25 observable cohorts, then settled at 75.3% in Month 6 (20 cohorts) and 68.5% in Month 12 (14 cohorts). Auto-renew cohorts retained 76.1% at Month 12 compared with 57.1% for manual cohorts, an 18.9 percentage-point gap. Multi-month plans dropped sharply at renewal boundaries: quarterly at Months 3 and 4, semiannual at Months 6 and 7, and annual at Months 13 and 14. Because active retention counts returning subscribers, an August 2016 reactivation wave of 16.3M NTD lifted mid-tenure rates on earlier 2016 cohorts.

### Segments, discounts, and free trials

In the clean 2016-01 to 2017-02 window, manual plans churned at 8.62% per month versus 3.45% for auto-renew plans, a 60% relative difference. Free-trial users churned at 9.81% per month (2.18x the 4.51% full-price rate), while full-window trial-to-paid conversion averaged 17.2%. Discount-only users churned less than full-price users in the clean window (2.65% per month, 0.59x full price). Their higher full-window rate (5.99%) comes from a 56.9% `other` churn share tied to zero-day imputed transactions in spring 2015. Across the full window, younger listeners aged 13 to 24 (9.25%) and manual-heavy registration channels (`channel_4` at 10.98%, `channel_3` at 9.34%) churned fastest, while `channel_7` (4.31%) churned least among major channels (excluding small `channel_13` at 3.21%, 2,901 members).

### Listening drop before churn

Across the full complete window, subscribers whose listening hours dropped by more than 50% from month `t-2` to `t-1` churned at 7.18%, compared with 5.34% for stable listeners (1.34x relative risk). Subscribers with no prior-month usage churned at 8.68% (1.63x stable listeners).

### Channel unit economics (margin and CAC assumed)

KKBox does not publish gross margin or acquisition cost. Assuming a 30% music-streaming gross margin (25% to 35% sensitivity), 12-month empirical LTV across 813,743 eligible members was 332.71 NTD (277.26 to 388.17 NTD). That implies a 3:1 break-even max CAC of 110.90 NTD, or 2.22x LTV:CAC at an illustrative 150 NTD CAC.

| Channel | Eligible 12m members | 12m empirical LTV (30% GM) | 25% to 35% GM range | Max CAC at 3:1 | LTV:CAC at 150 NTD CAC |
| --- | --- | --- | --- | --- | --- |
| Channel 9 | 261,947 | 352.97 NTD | 294.14 to 411.80 NTD | 117.66 NTD | 2.35x |
| Channel 7 | 232,065 | 338.35 NTD | 281.96 to 394.75 NTD | 112.78 NTD | 2.26x |
| Channel 3 | 130,505 | 321.49 NTD | 267.91 to 375.07 NTD | 107.16 NTD | 2.14x |
| Channel 4 | 41,983 | 308.47 NTD | 257.06 to 359.89 NTD | 102.82 NTD | 2.06x |
| Unknown (-1) | 147,243 | 304.65 NTD | 253.87 to 355.42 NTD | 101.55 NTD | 2.03x |

## Recommendations

| Action | Affected segment and baseline | Sized annual MRR impact | Metric to track |
| --- | --- | --- | --- |
| Convert manual plans to auto-renew billing | Manual renewal (8.62% vs 3.45% clean-window monthly churn; 47.2M NTD lost in 14m, 40.5M NTD/yr annualized) | ~2.4M to 4.9M NTD/yr observational upper bound at 10% to 20% conversion if migrated users match auto-renew churn (validate with a randomized rollout) | Auto-renew share, M1 active retention |
| Add pre-expiry reminders and payment retries | Passive auto-renew lapses (7.2M NTD over 13 non-spike months = 6.7M NTD/yr; 19.0M NTD over 14m including the 11.8M NTD Mar 2016 spike) | ~2.0M NTD/yr ex-spike at 30% recovery (0.6M NTD/yr gross profit at 30% assumed GM); up to ~4.9M NTD/yr (1.5M GP) if spikes recur | 30-day lapse recovery rate, billing spike alerts |
| Target Month 1 onboarding, free trials, and >50% usage drops | M1 drop (14.6%), clean-window free trials (9.81% churn; 17.2% full-window conversion), and >50% listening drops (7.18% vs 5.34% full window) | ~2.5M NTD/yr saved per 10% reduction in clean-window explicit cancels (25.0M NTD/yr annualized; 0.75M GP at 30% assumed GM) | M1 retention, trial-to-paid %, 30-day save rate |

## Assumptions and limits

- Gross margin (30%, sensitivity 25% to 35%) and CAC scenarios (150 to 600 NTD) are external assumptions, not KKBox records. None of the three recommendations depend on CAC assumptions.
- April and May 2015 contain zero-day imputed transactions that generate 51.5M NTD of `other` MRR churn without spell exits, so revenue sizing uses the clean 2016-01 to 2017-02 window. March 2017 is provisional because outcomes cross the 30-day right-censoring cutoff.
- Pre-2015 registrations with activity in January or February 2015 are isolated as left-censored legacy accounts. Demographics are sparse: 67.1% of raw ages are zero or negative (67.2% invalid overall) and 65.4% of gender values are missing.
- All segment comparisons are observational. Self-selection drives part of the gap between manual and auto-renew plans, so teams should run A/B tests before projecting full savings.
