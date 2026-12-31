import 'dart:async';
import 'dart:io';

import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

const rewardedUnitId = String.fromEnvironment('ADMOB_REWARDED_UNIT_ID');
const revenueCatKey = String.fromEnvironment('REVENUECAT_GOOGLE_API_KEY');
const revenueCatEntitlement = String.fromEnvironment('REVENUECAT_ENTITLEMENT');

class Commerce {
  bool get adsConfigured => Platform.isAndroid && rewardedUnitId.isNotEmpty;
  bool get subscriptionsConfigured =>
      Platform.isAndroid &&
      revenueCatKey.isNotEmpty &&
      revenueCatEntitlement.isNotEmpty;
  bool _adsInitialized = false;
  bool _purchasesInitialized = false;

  Future<bool> showRewardedAd() async {
    if (!adsConfigured) return false;
    if (!_adsInitialized) {
      await MobileAds.instance.initialize();
      _adsInitialized = true;
    }
    final result = Completer<bool>();
    var earned = false;
    unawaited(RewardedAd.load(
      adUnitId: rewardedUnitId,
      request: const AdRequest(nonPersonalizedAds: true),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdFailedToLoad: (error) {
          if (!result.isCompleted) result.completeError(error);
        },
        onAdLoaded: (ad) {
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (ad) {
              ad.dispose();
              if (!result.isCompleted) result.complete(earned);
            },
            onAdFailedToShowFullScreenContent: (ad, error) {
              ad.dispose();
              if (!result.isCompleted) result.completeError(error);
            },
          );
          ad
              .show(onUserEarnedReward: (_, __) => earned = true)
              .catchError((Object error) {
            ad.dispose();
            if (!result.isCompleted) result.completeError(error);
          });
        },
      ),
    ).catchError((Object error) {
      if (!result.isCompleted) result.completeError(error);
    }));
    return result.future;
  }

  Future<void> _configurePurchases() async {
    if (!_purchasesInitialized) {
      await Purchases.configure(PurchasesConfiguration(revenueCatKey));
      _purchasesInitialized = true;
    }
  }

  Future<List<Package>> offerings() async {
    await _configurePurchases();
    return (await Purchases.getOfferings()).current?.availablePackages ?? [];
  }

  Future<bool> purchase(Package package) async {
    await _configurePurchases();
    final customer = await Purchases.purchasePackage(package);
    return customer.entitlements.active.containsKey(revenueCatEntitlement);
  }

  Future<bool> restore() async {
    await _configurePurchases();
    final customer = await Purchases.restorePurchases();
    return customer.entitlements.active.containsKey(revenueCatEntitlement);
  }
}
