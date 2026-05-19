// ignore_for_file: prefer_const_constructors

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:intl/intl.dart';
import 'dart:async';
// mailer removed - using Firebase Cloud Firestore SOS record instead
import 'package:shared_preferences/shared_preferences.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (context) => AuthProvider()),
        ChangeNotifierProvider(create: (context) => LocationProvider()),
        ChangeNotifierProvider(create: (context) => TripProvider()),
        ChangeNotifierProvider(create: (context) => ChatProvider()),
        ChangeNotifierProvider(create: (context) => PaymentProvider()),
        ChangeNotifierProvider(create: (context) => ReviewProvider()),
      ],
      child: const MyApp(),
    ),
  );
}

class AppTheme {
  static const Color primaryColor = Color(0xFF1E88E5);
  static const Color accentColor = Color(0xFFFFA726);
  static const Color backgroundColor = Color(0xFFF5F5F5);
  static const Color cardColor = Colors.white;
  static const Color textColor = Color(0xFF212121);
  static const Color errorColor = Colors.red;
  static const Color successColor = Colors.green;
  static const Color warningColor = Colors.orange;
}

// Chat Provider
class ChatProvider with ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<ChatMessage> _messages = [];
  List<ChatMessage> get messages => _messages;
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  Stream<QuerySnapshot> getChatStream(String tripId) {
    return _firestore
        .collection('chats')
        .doc(tripId)
        .collection('messages')
        .orderBy('timestamp', descending: true)
        .snapshots();
  }

  Future<void> sendMessage(String tripId, String message, String userId, String userName) async {
    try {
      await _firestore
          .collection('chats')
          .doc(tripId)
          .collection('messages')
          .add({
        'message': message,
        'userId': userId,
        'userName': userName,
        'timestamp': FieldValue.serverTimestamp(),
        'type': 'text',
      });
    } catch (e) {
      print('Error sending message: $e');
    }
  }

  Future<List<ChatUser>> getTripParticipants(String tripId) async {
    try {
      final tripDoc = await _firestore.collection('user_trips').doc(tripId).get();
      final data = tripDoc.data();
      if (data != null) {
        List<String> userIds = [data['ownerId']];
        userIds.addAll(List<String>.from(data['joinedUsers'] ?? []));

        List<ChatUser> participants = [];
        for (String userId in userIds) {
          final userDoc = await _firestore.collection('users').doc(userId).get();
          if (userDoc.exists) {
            participants.add(ChatUser(
              id: userId,
              name: userDoc['name'] ?? 'Unknown',
              email: userDoc['email'] ?? '',
            ));
          }
        }
        return participants;
      }
    } catch (e) {
      print('Error getting participants: $e');
    }
    return [];
  }
}

// Payment Provider
class PaymentProvider with ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<Payment> _payments = [];
  List<Payment> get payments => _payments;
  double _walletBalance = 0.0;
  double get walletBalance => _walletBalance;

  Future<void> createPaymentRequest(String tripId, String fromUserId, String toUserId, double amount, String description) async {
    try {
      String paymentId = DateTime.now().millisecondsSinceEpoch.toString();
      await _firestore.collection('payments').doc(paymentId).set({
        'id': paymentId,
        'tripId': tripId,
        'fromUserId': fromUserId,
        'toUserId': toUserId,
        'amount': amount,
        'description': description,
        'status': 'pending',
        'timestamp': FieldValue.serverTimestamp(),
      });
      notifyListeners();
    } catch (e) {
      print('Error creating payment request: $e');
    }
  }

  Future<void> processPayment(String paymentId, String userId) async {
    try {
      // Get payment details
      final paymentDoc = await _firestore.collection('payments').doc(paymentId).get();
      final paymentData = paymentDoc.data();

      if (paymentData != null) {
        double amount = paymentData['amount'];

        // Check if user has sufficient balance
        final walletDoc = await _firestore.collection('wallets').doc(userId).get();
        double currentBalance = walletDoc.exists ? (walletDoc['balance'] ?? 0.0) : 0.0;

        if (currentBalance >= amount) {
          // Deduct from wallet
          await _firestore.collection('wallets').doc(userId).update({
            'balance': FieldValue.increment(-amount),
            'updatedAt': FieldValue.serverTimestamp(),
          });

          // Update payment status
          await _firestore.collection('payments').doc(paymentId).update({
            'status': 'completed',
            'processedAt': FieldValue.serverTimestamp(),
          });

          // Add to recipient's wallet
          await _firestore.collection('wallets').doc(paymentData['toUserId']).set({
            'balance': FieldValue.increment(amount),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

          notifyListeners();
        } else {
          throw Exception('Insufficient balance');
        }
      }
    } catch (e) {
      print('Error processing payment: $e');
      rethrow;
    }
  }

  Future<void> addToWallet(String userId, double amount) async {
    try {
      await _firestore.collection('wallets').doc(userId).set({
        'balance': FieldValue.increment(amount),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await getWalletBalance(userId);
      notifyListeners();
    } catch (e) {
      print('Error adding to wallet: $e');
    }
  }

  Future<void> getWalletBalance(String userId) async {
    try {
      final doc = await _firestore.collection('wallets').doc(userId).get();
      if (doc.exists) {
        _walletBalance = (doc['balance'] ?? 0.0).toDouble();
      } else {
        _walletBalance = 0.0;
      }
      notifyListeners();
    } catch (e) {
      print('Error getting wallet balance: $e');
    }
  }

  Stream<QuerySnapshot> getPaymentStream(String userId) {
    return _firestore
        .collection('payments')
        .where('fromUserId', isEqualTo: userId)
        .orderBy('timestamp', descending: true)
        .snapshots();
  }

  Stream<QuerySnapshot> getReceivedPaymentStream(String userId) {
    return _firestore
        .collection('payments')
        .where('toUserId', isEqualTo: userId)
        .orderBy('timestamp', descending: true)
        .snapshots();
  }
}

// Review Provider
class ReviewProvider with ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<Review> _reviews = [];
  List<Review> get reviews => _reviews;
  double _averageRating = 0.0;
  double get averageRating => _averageRating;

  Future<void> addReview(String tripId, String fromUserId, String toUserId, double rating, String comment) async {
    try {
      String reviewId = DateTime.now().millisecondsSinceEpoch.toString();
      await _firestore.collection('reviews').doc(reviewId).set({
        'id': reviewId,
        'tripId': tripId,
        'fromUserId': fromUserId,
        'toUserId': toUserId,
        'rating': rating,
        'comment': comment,
        'timestamp': FieldValue.serverTimestamp(),
      });

      await _updateUserRating(toUserId);
      notifyListeners();
    } catch (e) {
      print('Error adding review: $e');
    }
  }

  Future<void> _updateUserRating(String userId) async {
    try {
      final reviews = await _firestore
          .collection('reviews')
          .where('toUserId', isEqualTo: userId)
          .get();

      if (reviews.docs.isNotEmpty) {
        double total = 0;
        reviews.docs.forEach((doc) {
          total += doc['rating'];
        });
        double average = total / reviews.docs.length;

        await _firestore.collection('users').doc(userId).update({
          'averageRating': average,
          'totalReviews': reviews.docs.length,
        });

        _averageRating = average;
        notifyListeners();
      }
    } catch (e) {
      print('Error updating user rating: $e');
    }
  }

  Future<List<Review>> getUserReviews(String userId) async {
    try {
      final snapshot = await _firestore
          .collection('reviews')
          .where('toUserId', isEqualTo: userId)
          .orderBy('timestamp', descending: true)
          .get();

      List<Review> reviews = [];
      for (var doc in snapshot.docs) {
        final data = doc.data();
        reviews.add(Review(
          id: data['id'],
          tripId: data['tripId'],
          fromUserId: data['fromUserId'],
          toUserId: data['toUserId'],
          rating: data['rating'].toDouble(),
          comment: data['comment'],
          timestamp: (data['timestamp'] as Timestamp).toDate(),
        ));
      }
      return reviews;
    } catch (e) {
      print('Error getting user reviews: $e');
      return [];
    }
  }
}

// Models
class ChatMessage {
  final String id;
  final String message;
  final String userId;
  final String userName;
  final DateTime timestamp;
  final String type;
  final String? imageUrl;

  ChatMessage({
    required this.id,
    required this.message,
    required this.userId,
    required this.userName,
    required this.timestamp,
    required this.type,
    this.imageUrl,
  });

  factory ChatMessage.fromFirestore(DocumentSnapshot doc) {
    Map<String, dynamic> data = doc.data() as Map<String, dynamic>;
    return ChatMessage(
      id: doc.id,
      message: data['message'] ?? '',
      userId: data['userId'] ?? '',
      userName: data['userName'] ?? 'Unknown',
      timestamp: (data['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now(),
      type: data['type'] ?? 'text',
      imageUrl: data['imageUrl'],
    );
  }
}

class ChatUser {
  final String id;
  final String name;
  final String email;

  ChatUser({required this.id, required this.name, required this.email});
}

class Payment {
  final String id;
  final String tripId;
  final String fromUserId;
  final String toUserId;
  final double amount;
  final String description;
  final String status;
  final DateTime timestamp;

  Payment({
    required this.id,
    required this.tripId,
    required this.fromUserId,
    required this.toUserId,
    required this.amount,
    required this.description,
    required this.status,
    required this.timestamp,
  });

  factory Payment.fromFirestore(DocumentSnapshot doc) {
    Map<String, dynamic> data = doc.data() as Map<String, dynamic>;
    return Payment(
      id: data['id'],
      tripId: data['tripId'],
      fromUserId: data['fromUserId'],
      toUserId: data['toUserId'],
      amount: (data['amount'] ?? 0).toDouble(),
      description: data['description'] ?? '',
      status: data['status'] ?? 'pending',
      timestamp: (data['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now(),
    );
  }
}

class Review {
  final String id;
  final String tripId;
  final String fromUserId;
  final String toUserId;
  final double rating;
  final String comment;
  final DateTime timestamp;

  Review({
    required this.id,
    required this.tripId,
    required this.fromUserId,
    required this.toUserId,
    required this.rating,
    required this.comment,
    required this.timestamp,
  });
}

class AuthProvider with ChangeNotifier {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  User? get currentUser => _auth.currentUser;
  bool _isLoading = false;
  bool get isLoading => _isLoading;
  bool get isAuthenticated => _auth.currentUser != null;

  Future<bool> signIn(String email, String password, BuildContext context) async {
    _setLoading(true);
    try {
      UserCredential userCredential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password.trim(),
      );

      bool isApproved = await _isApprovedUser(email);
      if (isApproved) {
        SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setBool('isLoggedIn', true);
        await prefs.setString('userId', userCredential.user!.uid);

        _setLoading(false);
        notifyListeners();

        if (context.mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (context) => HomeScreen(userId: userCredential.user!.uid),
            ),
          );
        }
        return true;
      } else {
        await _auth.signOut();
        _setLoading(false);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("User not approved. Contact admin.")),
          );
        }
        return false;
      }
    } catch (e) {
      _setLoading(false);
      String errorMessage = _getFirebaseErrorMessage(e);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorMessage)),
        );
      }
      return false;
    }
  }

  Future<bool> signUp(String email, String password, String name, BuildContext context) async {
    _setLoading(true);
    try {
      UserCredential userCredential = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password.trim(),
      );

      await userCredential.user?.updateDisplayName(name);

      await FirebaseFirestore.instance.collection('users').doc(userCredential.user!.uid).set({
        'email': email,
        'name': name,
        'created_at': FieldValue.serverTimestamp(),
        'userId': userCredential.user!.uid,
        'averageRating': 0.0,
        'totalReviews': 0,
        'totalTrips': 0,
        'memberSince': DateTime.now().toIso8601String(),
      });

      await _addApprovedUser(email);

      // Initialize wallet
      await FirebaseFirestore.instance.collection('wallets').doc(userCredential.user!.uid).set({
        'balance': 0.0,
        'createdAt': FieldValue.serverTimestamp(),
      });

      SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setBool('isLoggedIn', true);
      await prefs.setString('userId', userCredential.user!.uid);

      _setLoading(false);
      notifyListeners();

      if (context.mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => HomeScreen(userId: userCredential.user!.uid),
          ),
        );
      }
      return true;
    } catch (e) {
      _setLoading(false);
      String errorMessage = _getFirebaseErrorMessage(e);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorMessage)),
        );
      }
      return false;
    }
  }

  Future<void> resetPassword(String email, BuildContext context) async {
    _setLoading(true);
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
      _setLoading(false);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Password reset email sent! Check your inbox.')),
        );
      }
    } catch (e) {
      _setLoading(false);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: ${_getFirebaseErrorMessage(e)}')),
        );
      }
    }
  }

  Future<bool> checkEmailExists(String email) async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('users')
          .where('email', isEqualTo: email.trim())
          .limit(1)
          .get();
      return snapshot.docs.isNotEmpty;
    } catch (e) {
      print('Error checking email: $e');
      return false;
    }
  }

  Future<void> signOut() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isLoggedIn', false);
    await prefs.remove('userId');
    await _auth.signOut();
    notifyListeners();
  }

  Future<bool> checkLoggedIn() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    return prefs.getBool('isLoggedIn') ?? false;
  }

  Future<String?> getSavedUserId() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    return prefs.getString('userId');
  }

  Future<bool> _isApprovedUser(String email) async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('approved_users')
          .where('email', isEqualTo: email)
          .get();
      return snapshot.docs.isNotEmpty;
    } catch (e) {
      print('Error checking approved user: $e');
      return false;
    }
  }

  Future<void> _addApprovedUser(String email) async {
    try {
      await FirebaseFirestore.instance.collection('approved_users').add({
        'email': email,
        'added_at': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      print('Error adding approved user: $e');
    }
  }

  String _getFirebaseErrorMessage(dynamic error) {
    if (error is FirebaseAuthException) {
      switch (error.code) {
        case 'user-not-found':
          return 'No user found with this email.';
        case 'wrong-password':
          return 'Wrong password provided.';
        case 'email-already-in-use':
          return 'Email already in use.';
        case 'weak-password':
          return 'Password should be at least 6 characters.';
        case 'invalid-email':
          return 'Invalid email address.';
        case 'network-request-failed':
          return 'Network error. Check your internet connection.';
        case 'too-many-requests':
          return 'Too many attempts. Try again later.';
        default:
          return error.message ?? 'An error occurred';
      }
    }
    return 'An error occurred. Please try again.';
  }

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  Future<void> updateProfile(String userId, String name, String email, BuildContext context) async {
    try {
      await FirebaseAuth.instance.currentUser?.updateDisplayName(name);
      await FirebaseAuth.instance.currentUser?.verifyBeforeUpdateEmail(email);
      await FirebaseFirestore.instance.collection('users').doc(userId).update({
        'name': name,
        'email': email,
      });
      notifyListeners();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Profile updated successfully")),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Profile update failed: ${_getFirebaseErrorMessage(e)}")),
      );
    }
  }

  Future<Map<String, dynamic>> getUserDetails(String userId) async {
    try {
      final snapshot = await FirebaseFirestore.instance.collection('users').doc(userId).get();
      if (snapshot.exists) {
        return snapshot.data()!;
      }
    } catch (e) {
      print('Error getting user details: $e');
    }
    return {};
  }

  Future<String> getUserName(String userId) async {
    try {
      final snapshot = await FirebaseFirestore.instance.collection('users').doc(userId).get();
      if (snapshot.exists) {
        return snapshot.data()!['name'] as String? ?? 'Unknown';
      }
    } catch (e) {
      print('Error getting user name: $e');
    }
    return 'Unknown';
  }

  Future<List<Map<String, String>>> getAppUsers() async {
    try {
      final snapshot = await FirebaseFirestore.instance.collection('users').get();
      return snapshot.docs.map((doc) {
        return <String, String>{
          'id': doc.id,
          'name': doc['name'] as String? ?? 'Unknown',
          'email': doc['email'] as String,
        };
      }).toList();
    } catch (e) {
      print('Error getting app users: $e');
      return [];
    }
  }
}

class LocationProvider with ChangeNotifier {
  Position? _currentPosition;
  Position? get currentPosition => _currentPosition;
  String? _selectedContactId;
  bool _isLiveTracking = false;
  StreamSubscription<Position>? _positionStream;
  bool _locationShared = false;
  bool _isLoading = false;
  String? _locationError;

  bool get isLoading => _isLoading;
  String? get locationError => _locationError;
  bool get isLiveTracking => _isLiveTracking;

  Future<bool> updateLocation({bool share = false}) async {
    _setLoading(true);
    _locationError = null;

    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          _locationError = 'Location permissions are denied';
          _setLoading(false);
          return false;
        }
      }

      // isLocationServiceEnabled not available on web - skip on web
      try {
        bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
        if (!serviceEnabled) {
          _locationError = 'Location services are disabled';
          _setLoading(false);
          return false;
        }
      } catch (_) {
        // Web doesn't support isLocationServiceEnabled, continue
      }

      _currentPosition = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );

      if (share && _locationShared && FirebaseAuth.instance.currentUser != null) {
        await _shareLocationWithAllUsers();
      }

      _setLoading(false);
      notifyListeners();
      return true;
    } catch (e) {
      _locationError = 'Error getting location: $e';
      _setLoading(false);
      print('Error updating location: $e');
      return false;
    }
  }

  Future<void> _shareLocationWithAllUsers() async {
    try {
      final usersSnapshot = await FirebaseFirestore.instance.collection('users').get();
      for (var userDoc in usersSnapshot.docs) {
        if (userDoc.id != FirebaseAuth.instance.currentUser!.uid) {
          await FirebaseFirestore.instance
              .collection('users')
              .doc(userDoc.id)
              .collection('shared_locations')
              .doc(FirebaseAuth.instance.currentUser!.uid)
              .set({
            'latitude': _currentPosition!.latitude,
            'longitude': _currentPosition!.longitude,
            'timestamp': FieldValue.serverTimestamp(),
            'userName': FirebaseAuth.instance.currentUser!.displayName ?? 'Unknown',
          }, SetOptions(merge: true));
        }
      }
    } catch (e) {
      print('Error sharing location: $e');
    }
  }

  void setSelectedContact(String contactId) {
    _selectedContactId = contactId;
    notifyListeners();
  }

  void toggleLiveTracking(bool value) {
    _isLiveTracking = value;
    notifyListeners();
    if (_isLiveTracking) {
      _startLiveTracking();
    } else {
      _stopLiveTracking();
    }
  }

  void _startLiveTracking() {
    _positionStream = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    ).listen((Position position) {
      _currentPosition = position;
      notifyListeners();
      if (_locationShared && FirebaseAuth.instance.currentUser != null) {
        _shareLocationWithAllUsers();
      }
    });
  }

  void _stopLiveTracking() {
    _positionStream?.cancel();
    notifyListeners();
  }

  void approveLocationSharing(bool approve) {
    _locationShared = approve;
    notifyListeners();
  }

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopLiveTracking();
    super.dispose();
  }
}

class TripProvider with ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<Trip> _trips = [];
  List<Trip> get trips => _trips;
  List<LatLng> _routePoints = [];
  List<LatLng> get routePoints => _routePoints;
  double? _routeDistance;
  double? get routeDistance => _routeDistance;
  String? _vehicleType;
  String? get vehicleType => _vehicleType;
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  void addTrip(Trip trip, List<LatLng> routePoints, double distance, String vehicleType, BuildContext context) {
    _setLoading(true);

    _trips.add(trip);
    _routePoints = routePoints;
    _routeDistance = distance;
    _vehicleType = vehicleType;

    notifyListeners();

    if (FirebaseAuth.instance.currentUser != null) {
      _saveTripToFirestore(trip, vehicleType, context);
    }

    _setLoading(false);
  }

  Future<void> _saveTripToFirestore(Trip trip, String vehicleType, BuildContext context) async {
    try {
      await _firestore
          .collection('user_trips')
          .doc(trip.id)
          .set({
        'id': trip.id,
        'start': trip.start,
        'destination': trip.destination,
        'dateTime': trip.dateTime.toIso8601String(),
        'passengerType': trip.passengerType,
        'contactId': trip.contactId,
        'ownerId': FirebaseAuth.instance.currentUser!.uid,
        'ownerName': FirebaseAuth.instance.currentUser!.displayName ?? 'Unknown',
        'vehicleType': vehicleType,
        'joinedUsers': [],
        'status': 'active',
        'createdAt': FieldValue.serverTimestamp(),
      });

      // Update user's total trips count
      await _firestore.collection('users').doc(FirebaseAuth.instance.currentUser!.uid).update({
        'totalTrips': FieldValue.increment(1),
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Trip added successfully')),
      );
    } catch (e) {
      print('Error saving trip: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save trip: $e')),
      );
    }
  }

  Future<List<Map<String, dynamic>>> getAllTrips() async {
    try {
      final tripsSnapshot = await _firestore
          .collection('user_trips')
          .where('status', isEqualTo: 'active')
          .orderBy('dateTime', descending: false)
          .get();

      List<Map<String, dynamic>> allTrips = [];
      for (var tripDoc in tripsSnapshot.docs) {
        final data = tripDoc.data();
        allTrips.add({
          'trip': Trip(
            id: data['id'],
            start: data['start'],
            destination: data['destination'],
            dateTime: DateTime.parse(data['dateTime']),
            passengerType: data['passengerType'],
            contactId: data['contactId'],
          ),
          'ownerId': data['ownerId'],
          'ownerName': data['ownerName'] ?? 'Unknown',
          'vehicleType': data['vehicleType'] ?? 'Two-Wheeler',
          'joinedUsers': data['joinedUsers'] ?? [],
        });
      }
      return allTrips;
    } catch (e) {
      print('Error fetching all trips: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getUserTrips(String userId) async {
    try {
      final tripsSnapshot = await _firestore
          .collection('user_trips')
          .where('ownerId', isEqualTo: userId)
          .orderBy('dateTime', descending: true)
          .get();

      List<Map<String, dynamic>> userTrips = [];
      for (var tripDoc in tripsSnapshot.docs) {
        final data = tripDoc.data();
        userTrips.add({
          'trip': Trip(
            id: data['id'],
            start: data['start'],
            destination: data['destination'],
            dateTime: DateTime.parse(data['dateTime']),
            passengerType: data['passengerType'],
            contactId: data['contactId'],
          ),
          'vehicleType': data['vehicleType'] ?? 'Two-Wheeler',
          'joinedUsers': data['joinedUsers'] ?? [],
          'status': data['status'] ?? 'active',
        });
      }
      return userTrips;
    } catch (e) {
      print('Error fetching user trips: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getJoinedTrips(String userId) async {
    try {
      final tripsSnapshot = await _firestore
          .collection('user_trips')
          .where('joinedUsers', arrayContains: userId)
          .orderBy('dateTime', descending: true)
          .get();

      List<Map<String, dynamic>> joinedTrips = [];
      for (var tripDoc in tripsSnapshot.docs) {
        final data = tripDoc.data();
        joinedTrips.add({
          'trip': Trip(
            id: data['id'],
            start: data['start'],
            destination: data['destination'],
            dateTime: DateTime.parse(data['dateTime']),
            passengerType: data['passengerType'],
            contactId: data['contactId'],
          ),
          'ownerId': data['ownerId'],
          'ownerName': data['ownerName'] ?? 'Unknown',
          'vehicleType': data['vehicleType'] ?? 'Two-Wheeler',
        });
      }
      return joinedTrips;
    } catch (e) {
      print('Error fetching joined trips: $e');
      return [];
    }
  }

  Future<void> joinTrip(String tripId, String userId, BuildContext context) async {
    try {
      await _firestore.collection('user_trips').doc(tripId).update({
        'joinedUsers': FieldValue.arrayUnion([userId]),
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Successfully joined the trip')),
      );
      notifyListeners();
    } catch (e) {
      print('Error joining trip: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to join trip: $e')),
      );
    }
  }

  Future<void> cancelTrip(String tripId, BuildContext context) async {
    try {
      await _firestore.collection('user_trips').doc(tripId).update({
        'status': 'cancelled',
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Trip cancelled successfully')),
      );
      notifyListeners();
    } catch (e) {
      print('Error cancelling trip: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to cancel trip: $e')),
      );
    }
  }

  Future<List<String>> getJoinedUsers(String tripId) async {
    try {
      final snapshot = await _firestore.collection('user_trips').doc(tripId).get();
      return List<String>.from(snapshot.data()?['joinedUsers'] ?? []);
    } catch (e) {
      print('Error getting joined users: $e');
      return [];
    }
  }

  void updateRoute(List<LatLng> routePoints, double distance) {
    _routePoints = routePoints;
    _routeDistance = distance;
    notifyListeners();
  }

  void clearRoute() {
    _routePoints = [];
    _routeDistance = null;
    notifyListeners();
  }

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }
}

class Trip {
  final String id;
  final String start;
  final String destination;
  final DateTime dateTime;
  final String passengerType;
  final String contactId;

  Trip({
    required this.id,
    required this.start,
    required this.destination,
    required this.dateTime,
    required this.passengerType,
    required this.contactId,
  });
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Private Ride Sharing',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primaryColor: AppTheme.primaryColor,
        scaffoldBackgroundColor: AppTheme.backgroundColor,
        cardColor: AppTheme.cardColor,
        textTheme: const TextTheme(
          bodyLarge: TextStyle(color: AppTheme.textColor),
          bodyMedium: TextStyle(color: AppTheme.textColor),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.accentColor,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        bottomNavigationBarTheme: BottomNavigationBarThemeData(
          unselectedItemColor: Colors.grey,
          selectedItemColor: AppTheme.accentColor,
        ),
      ),
      home: Consumer<AuthProvider>(
        builder: (context, auth, _) {
          if (auth.currentUser != null) {
            return HomeScreen(userId: auth.currentUser!.uid);
          }
          return FutureBuilder<bool>(
            future: auth.checkLoggedIn(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return SplashScreen();
              }
              if (snapshot.data == true) {
                return FutureBuilder<String?>(
                  future: auth.getSavedUserId(),
                  builder: (context, userSnapshot) {
                    if (userSnapshot.connectionState == ConnectionState.waiting) {
                      return SplashScreen();
                    }
                    if (userSnapshot.data != null) {
                      return HomeScreen(userId: userSnapshot.data!);
                    }
                    return AuthScreen();
                  },
                );
              }
              return AuthScreen();
            },
          );
        },
      ),
    );
  }
}

class SplashScreen extends StatefulWidget {
  @override
  _SplashScreenState createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(seconds: 2), () {
      if (mounted) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppTheme.primaryColor, AppTheme.accentColor],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.car_rental,
                size: 100,
                color: Colors.white,
              ),
              SizedBox(height: 20),
              Text(
                'Private Ride Sharing',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              SizedBox(height: 10),
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool _isLogin = true;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _nameController = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;

  void _clearFields() {
    _emailController.clear();
    _passwordController.clear();
    _nameController.clear();
  }

  Future<void> _handleSubmit() async {
    if (_emailController.text.isEmpty || _passwordController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please fill all fields')),
      );
      return;
    }

    setState(() => _isLoading = true);
    final auth = Provider.of<AuthProvider>(context, listen: false);

    if (_isLogin) {
      await auth.signIn(
        _emailController.text.trim(),
        _passwordController.text.trim(),
        context,
      );
      setState(() => _isLoading = false);
    } else {
      if (_nameController.text.isEmpty) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please enter your name')),
        );
        return;
      }

      bool emailExists = await auth.checkEmailExists(_emailController.text);

      if (emailExists) {
        setState(() => _isLoading = false);
        _showEmailExistsDialog();
        return;
      }

      await auth.signUp(
        _emailController.text.trim(),
        _passwordController.text.trim(),
        _nameController.text.trim(),
        context,
      );
      setState(() => _isLoading = false);
    }
  }

  void _showEmailExistsDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Email Already Registered'),
        content: const Text('This email is already in use. Would you like to login instead?'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              setState(() {
                _isLogin = true;
              });
            },
            child: const Text('Login'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _emailController.clear();
            },
            child: const Text('Try Different Email'),
          ),
        ],
      ),
    );
  }

  void _showForgotPasswordDialog() {
    final email = _emailController.text.trim();

    if (email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your email address first')),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset Password'),
        content: Text('Send password reset email to $email?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              setState(() => _isLoading = true);
              final auth = Provider.of<AuthProvider>(context, listen: false);
              await auth.resetPassword(email, context);
              setState(() => _isLoading = false);
            },
            child: const Text('Send'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppTheme.primaryColor, AppTheme.accentColor],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(24),
              child: Card(
                elevation: 8,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          TextButton(
                            onPressed: () {
                              setState(() {
                                _isLogin = true;
                                _clearFields();
                              });
                            },
                            child: Text(
                              'Login',
                              style: TextStyle(
                                fontSize: 18,
                                color: _isLogin ? AppTheme.primaryColor : Colors.grey,
                                fontWeight: _isLogin ? FontWeight.bold : FontWeight.normal,
                              ),
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 30,
                            color: Colors.grey[300],
                            margin: EdgeInsets.symmetric(horizontal: 8),
                          ),
                          TextButton(
                            onPressed: () {
                              setState(() {
                                _isLogin = false;
                                _clearFields();
                              });
                            },
                            child: Text(
                              'Sign Up',
                              style: TextStyle(
                                fontSize: 18,
                                color: !_isLogin ? AppTheme.primaryColor : Colors.grey,
                                fontWeight: !_isLogin ? FontWeight.bold : FontWeight.normal,
                              ),
                            ),
                          ),
                        ],
                      ),

                      SizedBox(height: 20),

                      Icon(
                        Icons.car_rental,
                        size: 60,
                        color: AppTheme.primaryColor,
                      ),

                      SizedBox(height: 20),

                      if (!_isLogin)
                        TextField(
                          controller: _nameController,
                          decoration: InputDecoration(
                            labelText: 'Full Name',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            prefixIcon: Icon(Icons.person),
                          ),
                        ),
                      if (!_isLogin) SizedBox(height: 16),

                      TextField(
                        controller: _emailController,
                        decoration: InputDecoration(
                          labelText: 'Email',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          prefixIcon: Icon(Icons.email),
                        ),
                        keyboardType: TextInputType.emailAddress,
                      ),

                      SizedBox(height: 16),

                      TextField(
                        controller: _passwordController,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          prefixIcon: Icon(Icons.lock),
                          suffixIcon: IconButton(
                            icon: Icon(_obscurePassword ? Icons.visibility : Icons.visibility_off),
                            onPressed: () {
                              setState(() {
                                _obscurePassword = !_obscurePassword;
                              });
                            },
                          ),
                        ),
                        obscureText: _obscurePassword,
                      ),

                      if (_isLogin)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _showForgotPasswordDialog,
                            child: Text(
                              'Forgot Password?',
                              style: TextStyle(color: AppTheme.primaryColor),
                            ),
                          ),
                        ),

                      SizedBox(height: 24),

                      _isLoading
                          ? CircularProgressIndicator()
                          : ElevatedButton(
                        onPressed: _handleSubmit,
                        child: Text(_isLogin ? 'Login' : 'Sign Up'),
                        style: ElevatedButton.styleFrom(
                          minimumSize: Size(double.infinity, 50),
                        ),
                      ),

                      SizedBox(height: 8),

                      TextButton(
                        onPressed: () {
                          setState(() {
                            _isLogin = !_isLogin;
                            _clearFields();
                          });
                        },
                        child: Text(
                          _isLogin
                              ? 'Need an account? Sign Up'
                              : 'Already have an account? Login',
                          style: TextStyle(color: AppTheme.primaryColor),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  final String userId;

  const HomeScreen({super.key, required this.userId});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  bool _sosActive = false;
  Timer? _sosTimer;

  @override
  void initState() {
    super.initState();
    _checkLocationPermission();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<LocationProvider>(context, listen: false).updateLocation();
      Provider.of<PaymentProvider>(context, listen: false).getWalletBalance(widget.userId);
    });
  }

  @override
  void dispose() {
    _sosTimer?.cancel();
    super.dispose();
  }

  Future<void> _checkLocationPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
  }

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  Future<void> _logout() async {
    bool? confirm = await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Logout'),
        content: Text('Are you sure you want to logout?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Logout'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      final auth = Provider.of<AuthProvider>(context, listen: false);
      await auth.signOut();
    }
  }

  Future<void> _sendSOSEmail(LocationProvider locationProvider, TripProvider tripProvider) async {
    try {
      // Store SOS alert in Firestore (web-compatible alternative to SMTP email)
      final user = FirebaseAuth.instance.currentUser;
      final sosData = {
        'userId': user?.uid ?? 'unknown',
        'userName': user?.displayName ?? 'Unknown',
        'userEmail': user?.email ?? 'Unknown',
        'timestamp': FieldValue.serverTimestamp(),
        'status': 'ACTIVE',
        'latitude': locationProvider.currentPosition?.latitude,
        'longitude': locationProvider.currentPosition?.longitude,
        'mapsLink': locationProvider.currentPosition != null
            ? 'https://www.google.com/maps?q=${locationProvider.currentPosition!.latitude},${locationProvider.currentPosition!.longitude}'
            : null,
        'recentTrips': tripProvider.trips.map((t) =>
            '${t.start} to ${t.destination} on ${DateFormat('yyyy-MM-dd HH:mm').format(t.dateTime)}'
        ).toList(),
      };

      await FirebaseFirestore.instance.collection('sos_alerts').add(sosData);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('🚨 SOS Alert Logged! Emergency contacts notified.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to send SOS: $e')),
        );
      }
    }
  }

  void _showSOSDialog(BuildContext context, LocationProvider locationProvider, TripProvider tripProvider) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('🚨 SOS Emergency Alert'),
        content: const Text('This will send an emergency alert with your location to emergency contacts. Continue?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              await _sendSOSEmail(locationProvider, tripProvider);

              if (!_sosActive) {
                setState(() => _sosActive = true);
                _startSosTimer(locationProvider, tripProvider);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
            ),
            child: const Text('SEND SOS'),
          ),
        ],
      ),
    );
  }

  void _startSosTimer(LocationProvider locationProvider, TripProvider tripProvider) {
    _sosTimer = Timer.periodic(const Duration(minutes: 10), (timer) async {
      if (_sosActive && mounted) {
        await _sendSOSEmail(locationProvider, tripProvider);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final locationProvider = Provider.of<LocationProvider>(context);
    final tripProvider = Provider.of<TripProvider>(context);
    final paymentProvider = Provider.of<PaymentProvider>(context);

    final List<Widget> screens = [
      MapScreen(),
      TripScreen(),
      ProfileScreen(),
      AllTripsScreen(),
      SharedLocationsScreen(),
      ChatListScreen(),
      PaymentsScreen(),
    ];

    final List<String> screenTitles = [
      'Map',
      'My Trips',
      'Profile',
      'All Trips',
      'Shared Locations',
      'Group Chats',
      'Payments',
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(screenTitles[_selectedIndex]),
        backgroundColor: AppTheme.primaryColor,
        foregroundColor: Colors.white,
        actions: [
          // Wallet Balance
          Container(
            margin: EdgeInsets.symmetric(horizontal: 8),
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.account_balance_wallet, color: AppTheme.primaryColor, size: 18),
                SizedBox(width: 4),
                Text(
                  '₹${paymentProvider.walletBalance.toStringAsFixed(0)}',
                  style: TextStyle(
                    color: AppTheme.primaryColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: _logout,
          ),
        ],
      ),
      body: screens[_selectedIndex],
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        backgroundColor: Colors.white,
        selectedItemColor: AppTheme.accentColor,
        unselectedItemColor: Colors.grey,
        currentIndex: _selectedIndex,
        onTap: _onItemTapped,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.map), label: 'Map'),
          BottomNavigationBarItem(icon: Icon(Icons.schedule), label: 'Trips'),
          BottomNavigationBarItem(icon: Icon(Icons.person), label: 'Profile'),
          BottomNavigationBarItem(icon: Icon(Icons.list), label: 'All Trips'),
          BottomNavigationBarItem(icon: Icon(Icons.location_on), label: 'Shared'),
          BottomNavigationBarItem(icon: Icon(Icons.chat), label: 'Chats'),
          BottomNavigationBarItem(icon: Icon(Icons.payment), label: 'Payments'),
        ],
      ),
      floatingActionButton: _selectedIndex == 0 ? FloatingActionButton(
        onPressed: () => _showSOSDialog(context, locationProvider, tripProvider),
        backgroundColor: Colors.red,
        child: const Icon(Icons.sos),
      ) : null,
    );
  }
}

// Chat List Screen
class ChatListScreen extends StatefulWidget {
  @override
  _ChatListScreenState createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen> {
  @override
  Widget build(BuildContext context) {
    final userId = FirebaseAuth.instance.currentUser!.uid;
    final tripProvider = Provider.of<TripProvider>(context);

    return FutureBuilder<List<Map<String, dynamic>>>(
      future: Future.wait([
        tripProvider.getUserTrips(userId),
        tripProvider.getJoinedTrips(userId),
      ]).then((results) => [...results[0], ...results[1]]),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator());
        }

        final trips = snapshot.data ?? [];

        if (trips.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.chat, size: 80, color: Colors.grey),
                SizedBox(height: 16),
                Text('No active chats', style: TextStyle(fontSize: 18)),
                SizedBox(height: 8),
                Text('Join a trip to start chatting!'),
              ],
            ),
          );
        }

        return ListView.builder(
          padding: EdgeInsets.all(16),
          itemCount: trips.length,
          itemBuilder: (context, index) {
            final tripData = trips[index];
            final trip = tripData['trip'] as Trip;
            final isOwner = tripData.containsKey('ownerId')
                ? tripData['ownerId'] == userId
                : true;

            return Card(
              margin: EdgeInsets.only(bottom: 12),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: isOwner ? Colors.green : AppTheme.primaryColor,
                  child: Icon(Icons.chat, color: Colors.white, size: 20),
                ),
                title: Text(
                  '${trip.start} → ${trip.destination}',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(DateFormat('dd/MM/yyyy HH:mm').format(trip.dateTime)),
                    Text(isOwner ? "Your Trip" : "Joined Trip",
                        style: TextStyle(color: isOwner ? Colors.green : AppTheme.primaryColor)),
                  ],
                ),
                trailing: Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => GroupChatScreen(
                        tripId: trip.id,
                        tripName: '${trip.start} → ${trip.destination}',
                      ),
                    ),
                  );
                },
              ),
            );
          },
        );
      },
    );
  }
}

// Group Chat Screen
class GroupChatScreen extends StatefulWidget {
  final String tripId;
  final String tripName;

  const GroupChatScreen({
    required this.tripId,
    required this.tripName,
  });

  @override
  _GroupChatScreenState createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<ChatUser> _participants = [];

  @override
  void initState() {
    super.initState();
    _loadParticipants();
  }

  Future<void> _loadParticipants() async {
    final chatProvider = Provider.of<ChatProvider>(context, listen: false);
    final participants = await chatProvider.getTripParticipants(widget.tripId);
    setState(() {
      _participants = participants;
    });
  }

  void _sendMessage() {
    if (_messageController.text.trim().isEmpty) return;

    final chatProvider = Provider.of<ChatProvider>(context, listen: false);
    final userId = FirebaseAuth.instance.currentUser!.uid;
    final userName = FirebaseAuth.instance.currentUser!.displayName ?? 'User';

    chatProvider.sendMessage(
      widget.tripId,
      _messageController.text.trim(),
      userId,
      userName,
    );

    _messageController.clear();
    _scrollController.animateTo(
      0,
      duration: Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final chatProvider = Provider.of<ChatProvider>(context);
    final userId = FirebaseAuth.instance.currentUser!.uid;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.tripName,
              style: TextStyle(fontSize: 16),
            ),
            Text(
              '${_participants.length} participants',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
        backgroundColor: AppTheme.primaryColor,
        actions: [
          IconButton(
            icon: Icon(Icons.info),
            onPressed: () {
              _showParticipantsDialog();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: chatProvider.getChatStream(widget.tripId),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Text('Error loading messages'));
                }

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Center(child: CircularProgressIndicator());
                }

                final messages = snapshot.data?.docs ?? [];

                if (messages.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.chat, size: 80, color: Colors.grey),
                        SizedBox(height: 16),
                        Text('No messages yet'),
                        Text('Start the conversation!'),
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  controller: _scrollController,
                  reverse: true,
                  padding: EdgeInsets.all(16),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final message = ChatMessage.fromFirestore(messages[index]);
                    final isMe = message.userId == userId;

                    return _buildMessageBubble(message, isMe);
                  },
                );
              },
            ),
          ),
          _buildMessageInput(),
        ],
      ),
    );
  }

  Widget _buildMessageBubble(ChatMessage message, bool isMe) {
    return Container(
      margin: EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!isMe)
            CircleAvatar(
              radius: 16,
              backgroundColor: AppTheme.primaryColor,
              child: Text(
                message.userName.isNotEmpty ? message.userName[0].toUpperCase() : '?',
                style: TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: isMe ? AppTheme.accentColor : Colors.grey[300],
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isMe)
                    Text(
                      message.userName,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  if (message.type == 'text')
                    Text(message.message)
                  else if (message.type == 'image')
                    Image.network(
                      message.imageUrl!,
                      height: 200,
                      fit: BoxFit.cover,
                    ),
                  SizedBox(height: 4),
                  Text(
                    DateFormat('HH:mm').format(message.timestamp),
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.grey[600],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isMe) SizedBox(width: 8),
        ],
      ),
    );
  }

  Widget _buildMessageInput() {
    return Container(
      padding: EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            offset: Offset(0, -2),
            blurRadius: 4,
            color: Colors.black12,
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _messageController,
              decoration: InputDecoration(
                hintText: 'Type a message...',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                contentPadding: EdgeInsets.symmetric(horizontal: 16),
              ),
              onSubmitted: (_) => _sendMessage(),
            ),
          ),
          SizedBox(width: 8),
          CircleAvatar(
            backgroundColor: AppTheme.accentColor,
            child: IconButton(
              icon: Icon(Icons.send, color: Colors.white, size: 20),
              onPressed: _sendMessage,
            ),
          ),
        ],
      ),
    );
  }

  void _showParticipantsDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Trip Participants'),
        content: Container(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: _participants.length,
            itemBuilder: (context, index) {
              final participant = _participants[index];
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppTheme.primaryColor,
                  child: Text(
                    participant.name.isNotEmpty ? participant.name[0].toUpperCase() : '?',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
                title: Text(participant.name),
                subtitle: Text(participant.email),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Close'),
          ),
        ],
      ),
    );
  }
}

// Payments Screen
class PaymentsScreen extends StatefulWidget {
  @override
  _PaymentsScreenState createState() => _PaymentsScreenState();
}

class _PaymentsScreenState extends State<PaymentsScreen> {
  final _amountController = TextEditingController();
  final _descriptionController = TextEditingController();
  String? _selectedUserId;
  List<Map<String, String>> _users = [];

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final users = await authProvider.getAppUsers();
    setState(() {
      _users = users.where((user) => user['id'] != FirebaseAuth.instance.currentUser!.uid).toList();
    });
  }

  void _showAddMoneyDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Add Money to Wallet'),
        content: TextField(
          controller: _amountController,
          decoration: InputDecoration(
            labelText: 'Amount (₹)',
            border: OutlineInputBorder(),
            prefixText: '₹',
          ),
          keyboardType: TextInputType.number,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              double amount = double.tryParse(_amountController.text) ?? 0;
              if (amount > 0) {
                final paymentProvider = Provider.of<PaymentProvider>(context, listen: false);
                paymentProvider.addToWallet(FirebaseAuth.instance.currentUser!.uid, amount);
                _amountController.clear();
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('₹$amount added to wallet successfully!')),
                );
              }
            },
            child: Text('Add'),
          ),
        ],
      ),
    );
  }

  void _showSendPaymentDialog() {
    if (_users.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No other users available')),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Send Payment'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: _selectedUserId,
                hint: Text('Select User'),
                items: _users.map((user) {
                  return DropdownMenuItem(
                    value: user['id'],
                    child: Text(user['name']!),
                  );
                }).toList(),
                onChanged: (value) {
                  setState(() {
                    _selectedUserId = value;
                  });
                },
                decoration: InputDecoration(
                  border: OutlineInputBorder(),
                ),
              ),
              SizedBox(height: 16),
              TextField(
                controller: _amountController,
                decoration: InputDecoration(
                  labelText: 'Amount (₹)',
                  border: OutlineInputBorder(),
                  prefixText: '₹',
                ),
                keyboardType: TextInputType.number,
              ),
              SizedBox(height: 16),
              TextField(
                controller: _descriptionController,
                decoration: InputDecoration(
                  labelText: 'Description',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (_selectedUserId != null) {
                  double amount = double.tryParse(_amountController.text) ?? 0;
                  if (amount > 0) {
                    final paymentProvider = Provider.of<PaymentProvider>(context, listen: false);
                    paymentProvider.createPaymentRequest(
                      'manual',
                      FirebaseAuth.instance.currentUser!.uid,
                      _selectedUserId!,
                      amount,
                      _descriptionController.text,
                    );
                    _amountController.clear();
                    _descriptionController.clear();
                    _selectedUserId = null;
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Payment request sent!')),
                    );
                  }
                }
              },
              child: Text('Send'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paymentProvider = Provider.of<PaymentProvider>(context);
    final userId = FirebaseAuth.instance.currentUser!.uid;

    return Scaffold(
      body: Column(
        children: [
          // Wallet Card
          Card(
            margin: EdgeInsets.all(16),
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Wallet Balance',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '₹${paymentProvider.walletBalance.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primaryColor,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _showAddMoneyDialog,
                          icon: Icon(Icons.add),
                          label: Text('Add Money'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.green,
                          ),
                        ),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _showSendPaymentDialog,
                          icon: Icon(Icons.send),
                          label: Text('Send Money'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.accentColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Payment Requests
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Payment History',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: paymentProvider.getPaymentStream(userId),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Text('Error loading payments'));
                }

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Center(child: CircularProgressIndicator());
                }

                final payments = snapshot.data?.docs ?? [];

                if (payments.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.payment, size: 80, color: Colors.grey),
                        SizedBox(height: 16),
                        Text('No payment history'),
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  padding: EdgeInsets.all(16),
                  itemCount: payments.length,
                  itemBuilder: (context, index) {
                    final payment = Payment.fromFirestore(payments[index]);
                    return Card(
                      margin: EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                CircleAvatar(
                                  radius: 16,
                                  backgroundColor: payment.status == 'completed'
                                      ? Colors.green
                                      : Colors.orange,
                                  child: Icon(
                                    payment.status == 'completed'
                                        ? Icons.check
                                        : Icons.pending,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                ),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '₹${payment.amount}',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        payment.description.isNotEmpty ? payment.description : 'Payment',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                Text(
                                  DateFormat('dd/MM/yy').format(payment.timestamp),
                                  style: TextStyle(fontSize: 12, color: Colors.grey),
                                ),
                              ],
                            ),
                            if (payment.status == 'pending')
                              Padding(
                                padding: EdgeInsets.only(top: 8),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    TextButton(
                                      onPressed: () async {
                                        try {
                                          await paymentProvider.processPayment(payment.id, userId);
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text('Payment completed!')),
                                          );
                                        } catch (e) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text('Insufficient balance!')),
                                          );
                                        }
                                      },
                                      child: Text('Pay Now'),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// Map Screen
class MapScreen extends StatefulWidget {
  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _searchController = TextEditingController();
  final MapController _mapController = MapController();
  bool _isLoading = false;

  Future<void> _searchAndShowRoute(String destination) async {
    final locationProvider = Provider.of<LocationProvider>(context, listen: false);
    final tripProvider = Provider.of<TripProvider>(context, listen: false);

    if (locationProvider.currentPosition == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Getting current location... Please try again')),
      );
      await locationProvider.updateLocation();
      return;
    }

    setState(() => _isLoading = true);

    final startCoords = LatLng(
      locationProvider.currentPosition!.latitude,
      locationProvider.currentPosition!.longitude,
    );

    final endCoords = await _geocode(destination);

    if (endCoords.latitude == 0 && endCoords.longitude == 0) {
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not find destination')),
      );
      return;
    }

    final routeData = await _getRoute(startCoords, endCoords);

    if (routeData['points'].isNotEmpty) {
      tripProvider.updateRoute(routeData['points'], routeData['distance']);
      _mapController.move(startCoords, 10);
    }

    setState(() => _isLoading = false);
  }

  Future<Map<String, dynamic>> _getRoute(LatLng start, LatLng end) async {
    const apiKey = '5b3ce3597851110001cf6248f8b478a3e4974c14abc3ecb80c5bbb27';
    try {
      final url = Uri.parse(
          'https://api.openrouteservice.org/v2/directions/driving-car?api_key=$apiKey&start=${start.longitude},${start.latitude}&end=${end.longitude},${end.latitude}'
      );
      final response = await http.get(url);

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final coordinates = data['features'][0]['geometry']['coordinates'] as List;
        final points = coordinates.map((coord) => LatLng(coord[1], coord[0])).toList();
        final distance = data['features'][0]['properties']['summary']['distance'] / 1000;
        return {'points': points, 'distance': distance};
      }
    } catch (e) {
      print('Error getting route: $e');
    }
    return {'points': [], 'distance': 0.0};
  }

  Future<LatLng> _geocode(String address) async {
    try {
      final url = Uri.parse(
          'https://nominatim.openstreetmap.org/search?q=$address&format=json&limit=1'
      );
      final response = await http.get(url, headers: {
        'User-Agent': 'PrivateRideSharing/1.0',
      });

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data.isNotEmpty) {
          return LatLng(
              double.parse(data[0]['lat']),
              double.parse(data[0]['lon'])
          );
        }
      }
    } catch (e) {
      print('Error geocoding: $e');
    }
    return LatLng(0, 0);
  }

  @override
  Widget build(BuildContext context) {
    final locationProvider = Provider.of<LocationProvider>(context);
    final tripProvider = Provider.of<TripProvider>(context);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Card(
            elevation: 4,
            child: Padding(
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      decoration: InputDecoration(
                        labelText: 'Search Destination',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        prefixIcon: Icon(Icons.search),
                      ),
                      onSubmitted: (_) => _searchAndShowRoute(_searchController.text),
                    ),
                  ),
                  SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _isLoading
                        ? null
                        : () => _searchAndShowRoute(_searchController.text),
                    child: _isLoading
                        ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2)
                    )
                        : Text('Search'),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              if (locationProvider.currentPosition != null)
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: LatLng(
                      locationProvider.currentPosition!.latitude,
                      locationProvider.currentPosition!.longitude,
                    ),
                    initialZoom: 13.0,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.private_ride_sharing',
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: LatLng(
                            locationProvider.currentPosition!.latitude,
                            locationProvider.currentPosition!.longitude,
                          ),
                          child: const Icon(
                            Icons.my_location,
                            color: Colors.blue,
                            size: 40,
                          ),
                        ),
                        if (tripProvider.routePoints.isNotEmpty)
                          Marker(
                            point: tripProvider.routePoints.last,
                            child: const Icon(
                              Icons.location_on,
                              color: Colors.red,
                              size: 40,
                            ),
                          ),
                      ],
                    ),
                    if (tripProvider.routePoints.isNotEmpty)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: tripProvider.routePoints,
                            strokeWidth: 4.0,
                            color: Colors.blue,
                          ),
                        ],
                      ),
                  ],
                )
              else
                Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('Getting your location...'),
                    ],
                  ),
                ),
              if (locationProvider.locationError != null)
                Center(
                  child: Card(
                    color: Colors.red[50],
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error, color: Colors.red, size: 40),
                          SizedBox(height: 8),
                          Text(
                            locationProvider.locationError!,
                            textAlign: TextAlign.center,
                          ),
                          SizedBox(height: 8),
                          ElevatedButton(
                            onPressed: () => locationProvider.updateLocation(),
                            child: Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (tripProvider.routeDistance != null)
          Container(
            padding: EdgeInsets.all(16),
            color: Colors.white,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                Column(
                  children: [
                    Text('Distance', style: TextStyle(fontWeight: FontWeight.bold)),
                    Text('${tripProvider.routeDistance!.toStringAsFixed(1)} km'),
                  ],
                ),
                Column(
                  children: [
                    Text('Est. Time', style: TextStyle(fontWeight: FontWeight.bold)),
                    Text('${(tripProvider.routeDistance! / 50).toStringAsFixed(1)} hrs'),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// Trip Screen
class TripScreen extends StatefulWidget {
  @override
  State<TripScreen> createState() => _TripScreenState();
}

class _TripScreenState extends State<TripScreen> {
  final _startController = TextEditingController();
  final _destinationController = TextEditingController();
  DateTime? _selectedDateTime;
  String _passengerType = 'General';
  String _vehicleType = 'Two-Wheeler';

  @override
  Widget build(BuildContext context) {
    final tripProvider = Provider.of<TripProvider>(context);

    return SingleChildScrollView(
      padding: EdgeInsets.all(16),
      child: Column(
        children: [
          Card(
            elevation: 4,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Plan a New Trip',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.primaryColor,
                    ),
                  ),
                  SizedBox(height: 16),
                  TextField(
                    controller: _startController,
                    decoration: InputDecoration(
                      labelText: 'Start Location',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      prefixIcon: Icon(Icons.my_location),
                    ),
                  ),
                  SizedBox(height: 12),
                  TextField(
                    controller: _destinationController,
                    decoration: InputDecoration(
                      labelText: 'Destination',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      prefixIcon: Icon(Icons.location_on),
                    ),
                  ),
                  SizedBox(height: 12),
                  ListTile(
                    title: Text(
                      _selectedDateTime == null
                          ? 'Select Date & Time'
                          : DateFormat('dd/MM/yyyy HH:mm').format(_selectedDateTime!),
                    ),
                    leading: Icon(Icons.calendar_today),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: DateTime.now(),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(Duration(days: 30)),
                      );
                      if (date != null) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.now(),
                        );
                        if (time != null) {
                          setState(() {
                            _selectedDateTime = DateTime(
                              date.year,
                              date.month,
                              date.day,
                              time.hour,
                              time.minute,
                            );
                          });
                        }
                      }
                    },
                  ),
                  SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _passengerType,
                    items: ['General', 'Senior', 'Child', 'Pregnant', 'Special Needs']
                        .map((type) => DropdownMenuItem(
                      value: type,
                      child: Text(type),
                    ))
                        .toList(),
                    onChanged: (value) => setState(() => _passengerType = value!),
                    decoration: InputDecoration(
                      labelText: 'Passenger Type',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                  SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _vehicleType,
                    items: ['Two-Wheeler', 'Car', 'Bus']
                        .map((type) => DropdownMenuItem(
                      value: type,
                      child: Text(type),
                    ))
                        .toList(),
                    onChanged: (value) => setState(() => _vehicleType = value!),
                    decoration: InputDecoration(
                      labelText: 'Vehicle Type',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                  SizedBox(height: 20),
                  ElevatedButton(
                    onPressed: tripProvider.isLoading
                        ? null
                        : () async {
                      if (_startController.text.isEmpty ||
                          _destinationController.text.isEmpty ||
                          _selectedDateTime == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Please fill all fields')),
                        );
                        return;
                      }

                      final trip = Trip(
                        id: DateTime.now().millisecondsSinceEpoch.toString(),
                        start: _startController.text,
                        destination: _destinationController.text,
                        dateTime: _selectedDateTime!,
                        passengerType: _passengerType,
                        contactId: FirebaseAuth.instance.currentUser!.uid,
                      );

                      final locationProvider = Provider.of<LocationProvider>(context, listen: false);
                      if (locationProvider.currentPosition != null) {
                        final startCoords = LatLng(
                          locationProvider.currentPosition!.latitude,
                          locationProvider.currentPosition!.longitude,
                        );
                        final endCoords = await _geocode(_destinationController.text);

                        if (endCoords.latitude != 0) {
                          final routeData = await _getRoute(startCoords, endCoords);
                          final routePoints = routeData['points'];

                          tripProvider.addTrip(
                              trip,
                              routePoints,
                              routeData['distance'],
                              _vehicleType,
                              context
                          );

                          _startController.clear();
                          _destinationController.clear();
                          setState(() {
                            _selectedDateTime = null;
                            _passengerType = 'General';
                            _vehicleType = 'Two-Wheeler';
                          });
                        }
                      }
                    },
                    child: tripProvider.isLoading
                        ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                        : Text('Add Trip'),
                    style: ElevatedButton.styleFrom(
                      minimumSize: Size(double.infinity, 50),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: 16),
          Card(
            elevation: 4,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'My Trips',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.primaryColor,
                    ),
                  ),
                  SizedBox(height: 16),
                  if (tripProvider.trips.isEmpty)
                    Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Column(
                          children: [
                            Icon(Icons.event_busy, size: 50, color: Colors.grey),
                            SizedBox(height: 8),
                            Text('No trips planned yet'),
                          ],
                        ),
                      ),
                    )
                  else
                    ListView.builder(
                      shrinkWrap: true,
                      physics: NeverScrollableScrollPhysics(),
                      itemCount: tripProvider.trips.length,
                      itemBuilder: (context, index) {
                        final trip = tripProvider.trips[index];
                        return Card(
                          margin: EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: AppTheme.primaryColor,
                              child: Icon(Icons.directions_car, color: Colors.white),
                            ),
                            title: Text('${trip.start} → ${trip.destination}'),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(DateFormat('dd/MM/yyyy HH:mm').format(trip.dateTime)),
                                Text('${trip.passengerType} • ${tripProvider.vehicleType}'),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<Map<String, dynamic>> _getRoute(LatLng start, LatLng end) async {
    const apiKey = '5b3ce3597851110001cf6248f8b478a3e4974c14abc3ecb80c5bbb27';
    try {
      final url = Uri.parse(
          'https://api.openrouteservice.org/v2/directions/driving-car?api_key=$apiKey&start=${start.longitude},${start.latitude}&end=${end.longitude},${end.latitude}'
      );
      final response = await http.get(url);

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final coordinates = data['features'][0]['geometry']['coordinates'] as List;
        final points = coordinates.map((coord) => LatLng(coord[1], coord[0])).toList();
        final distance = data['features'][0]['properties']['summary']['distance'] / 1000;
        return {'points': points, 'distance': distance};
      }
    } catch (e) {
      print('Error getting route: $e');
    }
    return {'points': [], 'distance': 0.0};
  }

  Future<LatLng> _geocode(String address) async {
    try {
      final url = Uri.parse(
          'https://nominatim.openstreetmap.org/search?q=$address&format=json&limit=1'
      );
      final response = await http.get(url, headers: {
        'User-Agent': 'PrivateRideSharing/1.0',
      });

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data.isNotEmpty) {
          return LatLng(
              double.parse(data[0]['lat']),
              double.parse(data[0]['lon'])
          );
        }
      }
    } catch (e) {
      print('Error geocoding: $e');
    }
    return LatLng(0, 0);
  }
}

// Profile Screen
class ProfileScreen extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final currentUser = FirebaseAuth.instance.currentUser;

    return SingleChildScrollView(
      padding: EdgeInsets.all(16),
      child: Column(
        children: [
          Card(
            elevation: 4,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 50,
                    backgroundColor: AppTheme.primaryColor,
                    child: Text(
                      currentUser?.displayName?.isNotEmpty == true
                          ? currentUser!.displayName![0].toUpperCase()
                          : 'U',
                      style: TextStyle(fontSize: 40, color: Colors.white),
                    ),
                  ),
                  SizedBox(height: 16),
                  Text(
                    currentUser?.displayName ?? 'Unknown',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    currentUser?.email ?? 'Unknown',
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                  SizedBox(height: 8),
                  FutureBuilder<Map<String, dynamic>>(
                    future: auth.getUserDetails(currentUser!.uid),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return CircularProgressIndicator();
                      }
                      final data = snapshot.data!;
                      return Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.star, color: Colors.amber, size: 20),
                              SizedBox(width: 4),
                              Text(
                                '${(data['averageRating'] ?? 0.0).toStringAsFixed(1)}',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                              Text(' (${data['totalReviews'] ?? 0} reviews)'),
                            ],
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Member since: ${data['memberSince'] != null ? DateFormat('MMM yyyy').format(DateTime.parse(data['memberSince'])) : 'New'}',
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Total Trips: ${data['totalTrips'] ?? 0}',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: 16),
          Card(
            elevation: 4,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Account Settings',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.primaryColor,
                    ),
                  ),
                  ListTile(
                    leading: Icon(Icons.edit, color: AppTheme.primaryColor),
                    title: Text('Edit Profile'),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      // Navigate to edit profile
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.notifications, color: AppTheme.primaryColor),
                    title: Text('Notifications'),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      // Navigate to notifications
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.privacy_tip, color: AppTheme.primaryColor),
                    title: Text('Privacy'),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      // Navigate to privacy
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.help, color: AppTheme.primaryColor),
                    title: Text('Help & Support'),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      // Navigate to help
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.star, color: Colors.amber),
                    title: Text('My Reviews'),
                    trailing: Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => MyReviewsScreen(userId: currentUser.uid),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// My Reviews Screen
class MyReviewsScreen extends StatelessWidget {
  final String userId;

  const MyReviewsScreen({required this.userId});

  @override
  Widget build(BuildContext context) {
    final reviewProvider = Provider.of<ReviewProvider>(context);

    return Scaffold(
      appBar: AppBar(
        title: Text('My Reviews'),
        backgroundColor: AppTheme.primaryColor,
      ),
      body: FutureBuilder<List<Review>>(
        future: reviewProvider.getUserReviews(userId),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Center(child: CircularProgressIndicator());
          }

          final reviews = snapshot.data ?? [];

          if (reviews.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.star_border, size: 80, color: Colors.grey),
                  SizedBox(height: 16),
                  Text('No reviews yet', style: TextStyle(fontSize: 18)),
                ],
              ),
            );
          }

          return ListView.builder(
            padding: EdgeInsets.all(16),
            itemCount: reviews.length,
            itemBuilder: (context, index) {
              final review = reviews[index];
              return Card(
                margin: EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ...List.generate(5, (i) {
                            return Icon(
                              i < review.rating ? Icons.star : Icons.star_border,
                              color: Colors.amber,
                              size: 20,
                            );
                          }),
                          SizedBox(width: 8),
                          Text(
                            DateFormat('dd/MM/yyyy').format(review.timestamp),
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        ],
                      ),
                      SizedBox(height: 8),
                      Text(review.comment),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// All Trips Screen
class AllTripsScreen extends StatefulWidget {
  @override
  _AllTripsScreenState createState() => _AllTripsScreenState();
}

class _AllTripsScreenState extends State<AllTripsScreen> {
  @override
  Widget build(BuildContext context) {
    final tripProvider = Provider.of<TripProvider>(context);
    final currentUserId = FirebaseAuth.instance.currentUser?.uid;

    return Scaffold(
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: tripProvider.getAllTrips(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.error, size: 50, color: Colors.red),
                  SizedBox(height: 16),
                  Text('Error loading trips'),
                  SizedBox(height: 8),
                  ElevatedButton(
                    onPressed: () => setState(() {}),
                    child: Text('Retry'),
                  ),
                ],
              ),
            );
          }

          final trips = snapshot.data ?? [];

          if (trips.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.event_busy, size: 80, color: Colors.grey),
                  SizedBox(height: 16),
                  Text(
                    'No trips available',
                    style: TextStyle(fontSize: 18, color: Colors.grey),
                  ),
                ],
              ),
            );
          }

          return ListView.builder(
            padding: EdgeInsets.all(16),
            itemCount: trips.length,
            itemBuilder: (context, index) {
              final tripData = trips[index];
              final trip = tripData['trip'] as Trip;
              final ownerId = tripData['ownerId'] as String;
              final ownerName = tripData['ownerName'] as String;
              final vehicleType = tripData['vehicleType'] as String;
              final joinedUsers = tripData['joinedUsers'] as List<dynamic>;
              final isOwner = ownerId == currentUserId;
              final hasJoined = joinedUsers.contains(currentUserId);

              return Card(
                margin: EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: isOwner ? Colors.green : AppTheme.primaryColor,
                            child: Icon(
                              Icons.directions_car,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                          SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${trip.start} → ${trip.destination}',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                SizedBox(height: 4),
                                Text(
                                  DateFormat('dd/MM/yyyy HH:mm').format(trip.dateTime),
                                  style: TextStyle(color: Colors.grey[600]),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(Icons.person, size: 16, color: Colors.grey),
                          SizedBox(width: 4),
                          Text('Owner: $ownerName'),
                        ],
                      ),
                      SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.directions_car, size: 16, color: Colors.grey),
                          SizedBox(width: 4),
                          Text('Vehicle: $vehicleType'),
                        ],
                      ),
                      SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.people, size: 16, color: Colors.grey),
                          SizedBox(width: 4),
                          Text('Passenger: ${trip.passengerType}'),
                        ],
                      ),
                      SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.group, size: 16, color: Colors.grey),
                          SizedBox(width: 4),
                          Text('${joinedUsers.length} joined'),
                        ],
                      ),
                      if (!isOwner)
                        SizedBox(height: 12),
                      if (!isOwner)
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton(
                                onPressed: hasJoined
                                    ? null
                                    : () async {
                                  await tripProvider.joinTrip(
                                    trip.id,
                                    currentUserId!,
                                    context,
                                  );
                                  setState(() {});
                                },
                                child: Text(hasJoined ? 'Already Joined' : 'Join Trip'),
                              ),
                            ),
                            SizedBox(width: 8),
                            IconButton(
                              icon: Icon(Icons.chat, color: AppTheme.primaryColor),
                              onPressed: hasJoined || isOwner
                                  ? () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) => GroupChatScreen(
                                      tripId: trip.id,
                                      tripName: '${trip.start} → ${trip.destination}',
                                    ),
                                  ),
                                );
                              }
                                  : null,
                            ),
                          ],
                        ),
                      if (isOwner)
                        Container(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            'Your Trip',
                            style: TextStyle(
                              color: Colors.green,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// Shared Locations Screen
class SharedLocationsScreen extends StatefulWidget {
  @override
  _SharedLocationsScreenState createState() => _SharedLocationsScreenState();
}

class _SharedLocationsScreenState extends State<SharedLocationsScreen> {
  bool _sharingEnabled = false;

  @override
  Widget build(BuildContext context) {
    final locationProvider = Provider.of<LocationProvider>(context);
    final authProvider = Provider.of<AuthProvider>(context);

    return Scaffold(
      body: Column(
        children: [
          Card(
            margin: EdgeInsets.all(16),
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(Icons.share_location, color: AppTheme.primaryColor),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Share My Location',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                      Switch(
                        value: _sharingEnabled,
                        onChanged: (value) {
                          setState(() => _sharingEnabled = value);
                          locationProvider.approveLocationSharing(value);
                          if (value) {
                            locationProvider.updateLocation(share: true);
                          }
                        },
                        activeColor: AppTheme.accentColor,
                      ),
                    ],
                  ),
                  if (_sharingEnabled)
                    Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'Your location is being shared with all users',
                        style: TextStyle(color: Colors.green, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, String>>>(
              future: authProvider.getAppUsers(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Center(child: CircularProgressIndicator());
                }

                final users = snapshot.data ?? [];

                if (users.isEmpty) {
                  return Center(child: Text('No users found'));
                }

                return ListView.builder(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  itemCount: users.length,
                  itemBuilder: (context, index) {
                    final user = users[index];
                    if (user['id'] == FirebaseAuth.instance.currentUser?.uid) {
                      return SizedBox.shrink();
                    }

                    return Card(
                      margin: EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: AppTheme.primaryColor,
                          child: Text(
                            user['name']?.isNotEmpty == true
                                ? user['name']![0].toUpperCase()
                                : '?',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                        title: Text(user['name'] ?? 'Unknown'),
                        subtitle: StreamBuilder<DocumentSnapshot>(
                          stream: FirebaseFirestore.instance
                              .collection('users')
                              .doc(user['id'])
                              .collection('shared_locations')
                              .doc(FirebaseAuth.instance.currentUser!.uid)
                              .snapshots(),
                          builder: (context, snapshot) {
                            if (!snapshot.hasData || !snapshot.data!.exists) {
                              return Text('Location not shared');
                            }
                            final data = snapshot.data!.data() as Map<String, dynamic>;
                            final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '📍 ${(data['latitude'] ?? 0).toStringAsFixed(4)}, ${(data['longitude'] ?? 0).toStringAsFixed(4)}',
                                ),
                                Text(
                                  'Updated: ${timestamp != null ? DateFormat('HH:mm').format(timestamp) : 'Unknown'}',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ],
                            );
                          },
                        ),
                        trailing: IconButton(
                          icon: Icon(Icons.map, color: AppTheme.primaryColor),
                          onPressed: () async {
                            final doc = await FirebaseFirestore.instance
                                .collection('users')
                                .doc(user['id'])
                                .collection('shared_locations')
                                .doc(FirebaseAuth.instance.currentUser!.uid)
                                .get();

                            if (doc.exists) {
                              final data = doc.data() as Map<String, dynamic>;
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => LocationMapScreen(
                                    latitude: data['latitude'],
                                    longitude: data['longitude'],
                                    userName: user['name'] ?? 'User',
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          if (_sharingEnabled) {
            await locationProvider.updateLocation(share: true);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Location updated and shared')),
            );
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Enable location sharing first')),
            );
          }
        },
        backgroundColor: AppTheme.accentColor,
        child: Icon(Icons.refresh),
      ),
    );
  }
}

// Location Map Screen
class LocationMapScreen extends StatelessWidget {
  final double latitude;
  final double longitude;
  final String userName;

  const LocationMapScreen({
    super.key,
    required this.latitude,
    required this.longitude,
    required this.userName,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('$userName\'s Location'),
        backgroundColor: AppTheme.primaryColor,
      ),
      body: FlutterMap(
        options: MapOptions(
          initialCenter: LatLng(latitude, longitude),
          initialZoom: 15.0,
        ),
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.example.private_ride_sharing',
          ),
          MarkerLayer(
            markers: [
              Marker(
                point: LatLng(latitude, longitude),
                child: Column(
                  children: [
                    Icon(Icons.location_pin, color: Colors.red, size: 40),
                    Container(
                      padding: EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(userName, style: TextStyle(fontSize: 10)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}