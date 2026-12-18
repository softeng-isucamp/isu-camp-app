import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:isu_camp_app/features/dashboard/screens/map_view_screen.dart';
import 'package:isu_camp_app/features/dashboard/widgets/navigation_sheets.dart';

import 'live_navigation_test.dart' show TestGps;

void main() {
  for (final indoor in [true, false]) {
    testWidgets(
        '${indoor ? 'indoor' : 'building'} search opens location dialog and preserves destination',
        (tester) async {
      final bytes = File('assets/images/logo_isu.webp').readAsBytesSync();
      await tester.binding.setSurfaceSize(const Size(1200, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MapViewScreen()));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.enterText(find.byType(TextField),
            indoor ? 'drawing room of COE' : 'College of Engineering');
        await tester.pump(const Duration(milliseconds: 200));
        final result = find.widgetWithText(
            ListTile, indoor ? 'New Drawing Room' : 'College of Engineering');
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: tester.getCenter(result));
        await mouse.down(tester.getCenter(result));
        await tester.pump(const Duration(milliseconds: 50));
        expect(result, findsOneWidget);
        await mouse.up();
        await mouse.removePointer();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(IndoorLocationDetailsDialog), findsOneWidget);
        expect(find.byType(BuildingDetailsSheet), findsNothing);
        expect(find.text('Room name: New Drawing Room'),
            indoor ? findsOneWidget : findsNothing);
        expect(find.text('Floor: 2nd Floor'),
            indoor ? findsOneWidget : findsNothing);
        if (!indoor) expect(find.text('Category: College'), findsOneWidget);
        expect(find.text('Building: College of Engineering'), findsOneWidget);
        await tester.tap(find.text('Get Directions'));
        await tester.pump(const Duration(milliseconds: 400));
        final panel =
            tester.widget<ChooseRouteSheet>(find.byType(ChooseRouteSheet));
        expect(panel.destinationRoom?.id, indoor ? '148' : null);
        expect(panel.destination.id, '64');
        await tester.pumpWidget(const SizedBox.shrink());
      },
          () => MockClient((request) async {
                if (request.url.path == '/campus/buildings') {
                  return http.Response(
                      jsonEncode({
                        'buildings': [
                          {
                            'id': '64',
                            'name': 'College of Engineering',
                            'category': 'College',
                            'latitude': 16.72,
                            'longitude': 121.69,
                            'rooms': [
                              {
                                'id': '148',
                                'title': 'New Drawing Room',
                                'category': 'room',
                                'floor': '2nd Floor'
                              }
                            ],
                          }
                        ]
                      }),
                      200);
                }
                return http.Response.bytes(bytes, 200,
                    headers: {'content-type': 'image/png'});
              }));
    });
  }

  testWidgets(
      'submitting search via enter opens draggable SearchResultsSheet with matching and related results',
      (tester) async {
    final bytes = File('assets/images/logo_isu.webp').readAsBytesSync();
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: MapViewScreen()));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.enterText(find.byType(TextField), 'Administration');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(SearchResultsSheet), findsOneWidget);
      expect(find.textContaining('SEARCH RESULTS'), findsOneWidget);
      Finder inSheet(Finder f) =>
          find.descendant(of: find.byType(SearchResultsSheet), matching: f);
      expect(inSheet(find.text('Administration Building')), findsOneWidget);
      await tester.scrollUntilVisible(
        inSheet(find.text('Administration Parking')),
        150,
        scrollable: inSheet(find.byType(Scrollable)).last,
      );
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Administration Parking')), findsOneWidget);
      expect(inSheet(find.text('DIRECTIONS')), findsWidgets);

      await tester.tap(inSheet(find.text('DIRECTIONS')).first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(ChooseRouteSheet), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
        () => MockClient((request) async {
              if (request.url.path == '/campus/buildings') {
                return http.Response(
                    jsonEncode({
                      'buildings': [
                        {
                          'id': '2',
                          'name': 'Administration Building',
                          'category': 'Administration',
                          'description': 'Main administration building',
                          'latitude': 16.72,
                          'longitude': 121.69,
                          'rooms': [],
                        },
                        {
                          'id': '99',
                          'name': 'Administration Parking',
                          'category': 'Parking',
                          'description': 'Parking area',
                          'isParking': true,
                          'latitude': 16.7205,
                          'longitude': 121.6905,
                          'rooms': [],
                        },
                      ]
                    }),
                    200);
              }
              return http.Response.bytes(bytes, 200,
                  headers: {'content-type': 'image/png'});
            }));
  });

  testWidgets(
      'local search re-ranks results when a GPS fix arrives', (tester) async {
    final previousGps = GeolocatorPlatform.instance;
    final gps = TestGps();
    GeolocatorPlatform.instance = gps;
    final bytes = File('assets/images/logo_isu.webp').readAsBytesSync();
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() async {
      GeolocatorPlatform.instance = previousGps;
      await gps.fixes.close();
      await tester.binding.setSurfaceSize(null);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: MapViewScreen()));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField), 'library');
      await tester.pump(const Duration(milliseconds: 400));

      // Before GPS fix, South Library appears first in building order.
      var southY =
          tester.getTopLeft(find.widgetWithText(ListTile, 'South Library')).dy;
      var northY =
          tester.getTopLeft(find.widgetWithText(ListTile, 'North Library')).dy;
      expect(southY, lessThan(northY));

      // Send a GPS fix right next to North Library -> must re-rank North first.
      gps.move(16.7230, 121.6900, speed: 0);
      await tester.pump(const Duration(milliseconds: 100));

      southY =
          tester.getTopLeft(find.widgetWithText(ListTile, 'South Library')).dy;
      northY =
          tester.getTopLeft(find.widgetWithText(ListTile, 'North Library')).dy;
      expect(northY, lessThan(southY));

      await tester.pumpWidget(const SizedBox.shrink());
    },
        () => MockClient((request) async {
              if (request.url.path == '/campus/buildings') {
                return http.Response(
                    jsonEncode({
                      'buildings': [
                        {
                          'id': '10',
                          'name': 'South Library',
                          'category': 'Campus services',
                          'description': 'Campus library south',
                          'latitude': 16.7180,
                          'longitude': 121.6900,
                          'rooms': [],
                        },
                        {
                          'id': '11',
                          'name': 'North Library',
                          'category': 'Campus services',
                          'description': 'Campus library north',
                          'latitude': 16.7230,
                          'longitude': 121.6900,
                          'rooms': [],
                        },
                      ]
                    }),
                    200);
              }
              if (request.url.path == '/campus/search') {
                return http.Response('{}', 503);
              }
              return http.Response.bytes(bytes, 200,
                  headers: {'content-type': 'image/png'});
            }));
  });
}
