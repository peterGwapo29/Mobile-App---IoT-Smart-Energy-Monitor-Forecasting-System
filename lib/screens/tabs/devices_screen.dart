import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final database = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL:
          'https://electricity-monitoring-c177f-default-rtdb.firebaseio.com/',
    );

    final ref = database.ref('switches');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Devices'),
      ),
      body: Center(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            buildSwitch(
              'Switch 1',
              ref.child('switch_gang_1/relayCmd'),
            ),
            const SizedBox(width: 32),
            buildSwitch(
              'Switch 2',
              ref.child('switch_gang_2/relayCmd'),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildSwitch(
    String label,
    DatabaseReference ref,
  ) {
    return StreamBuilder<DatabaseEvent>(
      stream: ref.onValue,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Text(
            'Connection error: ${snapshot.error}',
          );
        }

        if (!snapshot.hasData) {
          return const CircularProgressIndicator();
        }

        final value = snapshot.data!.snapshot.value;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            Switch(
              value: value == true,
              onChanged: (state) async {
                try {
                  await ref.set(state);
                } catch (e) {
                  debugPrint('Firebase error: $e');
                }
              },
            ),
          ],
        );
      },
    );
  }
}